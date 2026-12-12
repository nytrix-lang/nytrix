;; Keywords: net ldap rfc4511 ber directory bind
;; Strict definite-length LDAP BER message framing and simple-bind client.
;; References:
;; - core.os.net
;; - RFC 4511
module core.os.net.ldap(ldap_ber_tlv, ldap_parse_message, ldap_parse_result,
   ldap_parse_search_entry, ldap_bind_request, ldap_filter_encode, ldap_search_request,
   ldap_search_filter_request, ldap_connect, ldap_bind, ldap_search, ldap_search_filter,
   ldap_starttls, ldap_close)
use core
use core.str (_substr)
use core.str (split)
use core.math.bin (bytes_to_str, str_to_bytes, zero_list)
use core.os.net.socket (socket_connect, socket_set_timeout_ms, write_socket_all, read_socket_exact, close_socket)
use core.os.net.tls13 (tls13_client_handshake, tls13_write_application, tls13_read_application, tls13_close)
use core.os.net.err (NET_OK, NET_EINVAL, NET_EPROTO, NET_EIO, NET_EOVERFLOW)

def LDAP_MAX_MESSAGE=1048576

fn ldap_ber_tlv(str data,int pos=0,int end=-1) dict {
   if end<0 { end=data.len }
   if pos<0||end>data.len||pos+2>end { return {"ok":false,"error":NET_EPROTO} }
   def tag=load8(data,pos)&255
   if (tag&31)==31 { return {"ok":false,"error":NET_EPROTO} }
   def first=load8(data,pos+1)&255
   if first==128 { return {"ok":false,"error":NET_EPROTO} }
   mut length=first
   mut header=2
   if first>127 {
      def count=first&127
      if count<1||count>4||pos+2+count>end { return {"ok":false,"error":NET_EPROTO} }
      if load8(data,pos+2)==0 { return {"ok":false,"error":NET_EPROTO} }
      length=0
      mut i=0
      while i<count { length=length*256+(load8(data,pos+2+i)&255) i+=1 }
      if length<128 { return {"ok":false,"error":NET_EPROTO} }
      if count>1 && length<256 { return {"ok":false,"error":NET_EPROTO} }
      if count>2 && length<65536 { return {"ok":false,"error":NET_EPROTO} }
      header+=count
   }
   if length<0||length>LDAP_MAX_MESSAGE||pos+header+length>end { return {"ok":false,"error":NET_EOVERFLOW} }
   {"ok":true,"error":NET_OK,"tag":tag,"length":length,"header_len":header,
      "value_start":pos+header,"value_end":pos+header+length,
      "value":_substr(data,pos+header,pos+header+length),"next":pos+header+length}
}

fn ldap_parse_message(str data) dict {
   def outer=ldap_ber_tlv(data,0,data.len)
   if !outer.get("ok",false)||int(outer.get("tag",0))!=48||int(outer.get("next",0))!=data.len { return {"ok":false,"error":NET_EPROTO,"stage":"outer"} }
   def content_start=int(outer.get("value_start",0))
   def content_end=int(outer.get("value_end",0))
   def id=ldap_ber_tlv(data,content_start,content_end)
   if !id.get("ok",false)||int(id.get("tag",0))!=2 { return {"ok":false,"error":NET_EPROTO,"stage":"id"} }
   mut idraw=""
   if is_str(id.get("value","")) { idraw=id.get("value","") }
   if idraw.len<1||idraw.len>4||(load8(idraw,0)&128)!=0||(idraw.len>1&&load8(idraw,0)==0&&(load8(idraw,1)&128)==0) { return {"ok":false,"error":NET_EPROTO,"stage":"idvalue"} }
   mut message_id=0
   mut i=0
   while i<idraw.len { message_id=message_id*256+(load8(idraw,i)&255) i+=1 }
   def op=ldap_ber_tlv(data,int(id.get("next",0)),content_end)
   if !op.get("ok",false)||int(op.get("next",0))!=content_end { return {"ok":false,"error":NET_EPROTO,"stage":"op"} }
   {"ok":true,"error":NET_OK,"message_id":message_id,"op_tag":op.get("tag",0),
      "op_value_start":op.get("value_start",0),"op_value_end":op.get("value_end",0),
      "op_value":op.get("value",""),"raw":data}
}

fn ldap_parse_result(dict message) dict {
   if !message.get("ok",false) { return {"ok":false,"error":NET_EPROTO} }
   def op=int(message.get("op_tag",0))
   if op!=0x61&&op!=0x65&&op!=0x67&&op!=0x69&&op!=0x78 { return {"ok":false,"error":NET_EPROTO} }
   mut raw=""
   if is_str(message.get("raw","")) { raw=message.get("raw","") }
   def body_start=int(message.get("op_value_start",0))
   def body_end=int(message.get("op_value_end",0))
   def code=ldap_ber_tlv(raw,body_start,body_end)
   if !code.get("ok",false)||int(code.get("tag",0))!=10||int(code.get("length",0))<1||int(code.get("length",0))>4 { return {"ok":false,"error":NET_EPROTO} }
   mut n=0
   mut val=""
   if is_str(code.get("value","")) { val=code.get("value","") }
   mut i=0
   while i<val.len { n=n*256+(load8(val,i)&255) i+=1 }
   def dn=ldap_ber_tlv(raw,int(code.get("next",0)),body_end)
   if !dn.get("ok",false)||int(dn.get("tag",0))!=4 { return {"ok":false,"error":NET_EPROTO} }
   def diag=ldap_ber_tlv(raw,int(dn.get("next",0)),body_end)
   if !diag.get("ok",false)||int(diag.get("tag",0))!=4||int(diag.get("next",0))!=body_end { return {"ok":false,"error":NET_EPROTO} }
   {"ok":true,"error":NET_OK,"result_code":n,"matched_dn":dn.get("value",""),"diagnostic":diag.get("value","")}
}

fn _ldap_length(int n) str {
   if n<128 { return bytes_to_str([n]) }
   mut octets=[]
   mut v=n
   while v>0 { octets=octets.append(v&255) v=v/256 }
   mut out=bytes_to_str([128|octets.len])
   mut i=octets.len-1
   while i>=0 { out=out+bytes_to_str([int(octets[i])&255]) i-=1 }
   out
}

fn _ldap_tlv(int tag,str value) str { bytes_to_str([tag&255])+_ldap_length(value.len)+value }

fn _ldap_int(int n) str {
   mut out=[]
   mut v=n
   while v>0 { out=out.append(v&255) v=v/256 }
   if out.len==0 { out=[0] }
   if (int(out[out.len-1])&128)!=0 { out=out.append(0) }
   mut raw=""
   mut i=out.len-1
   while i>=0 { raw=raw+bytes_to_str([int(out[i])&255]) i-=1 }
   _ldap_tlv(2,raw)
}

fn _ldap_text_safe(str value) bool {
   mut i=0
   while i<value.len {
      def c=load8(value,i)
      if c<32||c==127 { return false }
      i+=1
   }
   true
}

fn _ldap_desc_safe(str value) bool {
   if value.len==0||value.len>1024 { return false }
   mut previous_sep=true
   mut i=0
   while i<value.len {
      def c=load8(value,i)
      def alpha=(c>=65&&c<=90)||(c>=97&&c<=122)
      def digit=c>=48&&c<=57
      if alpha||digit||c==45||c==46 { previous_sep=false }
      elif c==59 {
         if previous_sep||i==value.len-1 { return false }
         previous_sep=true
      } else { return false }
      i+=1
   }
   !previous_sep
}

fn _ldap_enum(int n) str {
   mut raw=""
   mut v=n
   if v==0 { raw=bytes_to_str([0]) }
   while v>0 { raw=bytes_to_str([v&255])+raw v=v/256 }
   if raw.len==0 { return "" }
   if (load8(raw,0)&128)!=0 { raw=bytes_to_str([0])+raw }
   _ldap_tlv(10,raw)
}

fn _ldap_hex(int c) int {
   if c>=48&&c<=57 { return c-48 }
   if c>=65&&c<=70 { return c-55 }
   if c>=97&&c<=102 { return c-87 }
   -1
}

fn _ldap_filter_item(str item) dict {
   if item.len==0||item.len>8192 { return {"ok":false} }
   mut extensible=-1
   mut approx=-1
   mut greater=-1
   mut less=-1
   mut equal=-1
   mut i=0
   while i<item.len {
      def c=load8(item,i)
      if c==92 { i+=3 continue }
      if c==58&&i+1<item.len&&load8(item,i+1)==61 { extensible=i break }
      if c==126&&i+1<item.len&&load8(item,i+1)==61 { approx=i break }
      if c==62&&i+1<item.len&&load8(item,i+1)==61 { greater=i break }
      if c==60&&i+1<item.len&&load8(item,i+1)==61 { less=i break }
      if c==61 { equal=i break }
      i+=1
   }
   if extensible>=0 {
      def left=_substr(item,0,extensible)
      def parts=split(left,":")
      mut attribute=""
      mut rule=""
      mut dn=false
      if parts.len>0 { attribute=to_str(parts.get(0,"")) }
      mut j=1
      while j<parts.len {
         def field=to_str(parts.get(j,""))
         if field=="dn"&&!dn { dn=true }
         elif field.len>0&&rule.len==0 { rule=field }
         else { return {"ok":false} }
         j+=1
      }
      if (attribute.len==0&&rule.len==0)||(attribute.len>0&&!_ldap_desc_safe(attribute))||(rule.len>0&&!_ldap_desc_safe(rule)) { return {"ok":false} }
      def assertion=_ldap_decode_assertion(item,extensible+2,item.len)
      if !assertion.get("ok",false) { return {"ok":false} }
      mut body=""
      if rule.len>0 { body=body+_ldap_tlv(0x81,rule) }
      if attribute.len>0 { body=body+_ldap_tlv(0x82,attribute) }
      body=body+_ldap_tlv(0x83,to_str(assertion.get("value","")))
      body=body+_ldap_tlv(0x84,bytes_to_str([dn?255:0]))
      return {"ok":true,"filter":_ldap_tlv(0xa9,body)}
   }
   mut op=equal
   mut tag=0xa3
   mut oplen=1
   if approx>=0 { op=approx tag=0xa8 oplen=2 }
   elif greater>=0 { op=greater tag=0xa5 oplen=2 }
   elif less>=0 { op=less tag=0xa6 oplen=2 }
   if op<0 { return {"ok":false} }
   def attribute=_substr(item,0,op)
   if !_ldap_desc_safe(attribute) { return {"ok":false} }
   def assertion=_ldap_decode_assertion(item,op+oplen,item.len)
   if !assertion.get("ok",false) { return {"ok":false} }
   def value=to_str(assertion.get("value",""))
   def stars=int(assertion.get("stars",0))
   if op!=equal&&stars>0 { return {"ok":false} }
   if op==equal&&stars>0 {
      if stars==1&&bool(assertion.get("leading",false))&&bool(assertion.get("trailing",false)) { return {"ok":true,"filter":_ldap_tlv(0x87,attribute)} }
      def segments=assertion.get("segments",[])
      mut body=""
      mut k=0
      while k<segments.len {
         def component=to_str(segments.get(k,""))
         if component.len>0 {
            if k==0&&!bool(assertion.get("leading",false)) { body=body+_ldap_tlv(0x80,component) }
            elif k==segments.len-1&&!bool(assertion.get("trailing",false)) { body=body+_ldap_tlv(0x82,component) }
            else { body=body+_ldap_tlv(0x81,component) }
         }
         k+=1
      }
      if body.len==0 { return {"ok":false} }
      return {"ok":true,"filter":_ldap_tlv(0xa4,_ldap_tlv(48,_ldap_tlv(4,attribute)+body))}
   }
   {"ok":true,"filter":_ldap_tlv(tag,_ldap_tlv(4,attribute)+_ldap_tlv(4,value))}
}

fn _ldap_decode_assertion(str input,int start,int end) dict {
   if start<0||end>input.len||start>end { return {"ok":false} }
   mut value=""
   mut segment=""
   mut segments=[]
   mut stars=0
   mut leading=false
   mut trailing=false
   mut i=start
   while i<end {
      def c=load8(input,i)
      if c==92 {
         if i+2>=end { return {"ok":false} }
         def hi=_ldap_hex(load8(input,i+1))
         def lo=_ldap_hex(load8(input,i+2))
         if hi<0||lo<0 { return {"ok":false} }
         def decoded=bytes_to_str([hi*16+lo])
         value=value+decoded
         segment=segment+decoded
         i+=3
      } elif c==42 {
         if stars==0&&i==start { leading=true }
         segments=segments.append(segment)
         segment=""
         stars+=1
         trailing=i==end-1
         i+=1
      } elif c==40||c==41||c==0 {
         return {"ok":false}
      } else {
         def one=bytes_to_str([c])
         value=value+one
         segment=segment+one
         i+=1
      }
   }
   segments=segments.append(segment)
   {"ok":true,"value":value,"segments":segments,"stars":stars,"leading":leading,"trailing":trailing}
}

fn _ldap_filter_parse(str filter,int start,int depth) dict {
   if depth>16||start<0||start+2>filter.len||load8(filter,start)!=40 { return {"ok":false} }
   def op=load8(filter,start+1)
   if op==38||op==124 {
      mut children=""
      mut p=start+2
      mut count=0
      while p<filter.len&&load8(filter,p)==40 {
         def child=_ldap_filter_parse(filter,p,depth+1)
         if !child.get("ok",false) { return {"ok":false} }
         children=children+to_str(child.get("filter",""))
         p=int(child.get("next",p))
         count+=1
         if count>128 { return {"ok":false} }
      }
      if count==0||p>=filter.len||load8(filter,p)!=41 { return {"ok":false} }
      return {"ok":true,"filter":_ldap_tlv(op==38?0xa0:0xa1,children),"next":p+1}
   }
   if op==33 {
      def child=_ldap_filter_parse(filter,start+2,depth+1)
      if !child.get("ok",false) { return {"ok":false} }
      def p=int(child.get("next",0))
      if p>=filter.len||load8(filter,p)!=41 { return {"ok":false} }
      return {"ok":true,"filter":_ldap_tlv(0xa2,to_str(child.get("filter",""))),"next":p+1}
   }
   mut p=start+1
   mut escaped=false
   while p<filter.len {
      def c=load8(filter,p)
      if escaped { escaped=false p+=1 continue }
      if c==92 { escaped=true p+=1 continue }
      if c==40 { return {"ok":false} }
      if c==41 { break }
      p+=1
   }
   if p>=filter.len||escaped { return {"ok":false} }
   def item=_substr(filter,start+1,p)
   def parsed=_ldap_filter_item(item)
   if !parsed.get("ok",false) { return {"ok":false} }
   {"ok":true,"filter":parsed.get("filter",""),"next":p+1}
}

fn ldap_filter_encode(str filter) str {
   if filter.len<3||filter.len>65535 { return "" }
   def parsed=_ldap_filter_parse(filter,0,0)
   if !parsed.get("ok",false)||int(parsed.get("next",0))!=filter.len { return "" }
   to_str(parsed.get("filter",""))
}

fn ldap_parse_search_entry(dict message) dict {
   if !message.get("ok",false)||int(message.get("op_tag",0))!=0x64 { return {"ok":false,"error":NET_EPROTO} }
   def raw=to_str(message.get("raw",""))
   def start=int(message.get("op_value_start",0))
   def end=int(message.get("op_value_end",0))
   def dn=ldap_ber_tlv(raw,start,end)
   if !dn.get("ok",false)||int(dn.get("tag",0))!=4 { return {"ok":false,"error":NET_EPROTO} }
   def attrs=ldap_ber_tlv(raw,int(dn.get("next",0)),end)
   if !attrs.get("ok",false)||int(attrs.get("tag",0))!=48||int(attrs.get("next",0))!=end { return {"ok":false,"error":NET_EPROTO} }
   mut out=[]
   mut p=int(attrs.get("value_start",0))
   def attrs_end=int(attrs.get("value_end",0))
   while p<attrs_end {
      def row=ldap_ber_tlv(raw,p,attrs_end)
      if !row.get("ok",false)||int(row.get("tag",0))!=48 { return {"ok":false,"error":NET_EPROTO} }
      def name=ldap_ber_tlv(raw,int(row.get("value_start",0)),int(row.get("value_end",0)))
      if !name.get("ok",false)||int(name.get("tag",0))!=4 { return {"ok":false,"error":NET_EPROTO} }
      def set=ldap_ber_tlv(raw,int(name.get("next",0)),int(row.get("value_end",0)))
      if !set.get("ok",false)||int(set.get("tag",0))!=49||int(set.get("next",0))!=int(row.get("value_end",0)) { return {"ok":false,"error":NET_EPROTO} }
      mut values=[]
      mut q=int(set.get("value_start",0))
      def set_end=int(set.get("value_end",0))
      while q<set_end {
         def value=ldap_ber_tlv(raw,q,set_end)
         if !value.get("ok",false)||int(value.get("tag",0))!=4 { return {"ok":false,"error":NET_EPROTO} }
         values=values.append(value.get("value",""))
         q=int(value.get("next",0))
      }
      out=out.append({"name":name.get("value",""),"values":values})
      p=int(row.get("next",0))
   }
   {"ok":true,"error":NET_OK,"dn":dn.get("value",""),"attributes":out}
}

fn ldap_search_request(int message_id,str base,int scope,str attribute,str value,list attributes=[]) str {
   if !_ldap_desc_safe(attribute)||!_ldap_text_safe(value) { return "" }
   def escaped=_ldap_filter_escape(value)
   ldap_search_filter_request(message_id,base,scope,"("+attribute+"="+escaped+")",attributes)
}

fn _ldap_filter_escape(str value) str {
   mut out=""
   mut i=0
   while i<value.len {
      def c=load8(value,i)&255
      if c==0||c==40||c==41||c==42||c==92||c<32||c>=127 {
         def hex="0123456789ABCDEF"
         out=out+"\\"+_substr(hex,(c>>4)&15,((c>>4)&15)+1)+_substr(hex,c&15,(c&15)+1)
      } else { out=out+bytes_to_str([c]) }
      i+=1
   }
   out
}

fn ldap_search_filter_request(int message_id,str base,int scope,str filter_text,list attributes=[]) str {
   if message_id<0||message_id>2147483647||base.len>65535||scope<0||scope>2||attributes.len>128||!_ldap_text_safe(base) { return "" }
   def filter=ldap_filter_encode(filter_text)
   if filter.len==0 { return "" }
   mut attr_list=""
   mut i=0
   while i<attributes.len {
      def a=to_str(attributes.get(i,""))
      if !_ldap_desc_safe(a) { return "" }
      attr_list=attr_list+_ldap_tlv(4,a)
      i+=1
   }
   def op=_ldap_tlv(4,base)+_ldap_enum(scope)+_ldap_enum(0)+_ldap_int(1000)+_ldap_int(30)+bytes_to_str([1,1,0])+filter+_ldap_tlv(48,attr_list)
   _ldap_tlv(48,_ldap_int(message_id)+_ldap_tlv(0x63,op))
}

fn ldap_bind_request(int message_id,str dn,str password) str {
   if message_id<0||message_id>2147483647||dn.len>65535||password.len>65535 { return "" }
   def bind=_ldap_int(3)+_ldap_tlv(4,dn)+_ldap_tlv(0x80,password)
   _ldap_tlv(48,_ldap_int(message_id)+_ldap_tlv(0x60,bind))
}

fn _ldap_read_exact(dict session,int want) dict {
   def fd=int(session.get("fd",-1))
   mut buffer=to_str(session.get("rxbuf",""))
   while buffer.len<want {
      if session.get("secure",false) {
         def rec=tls13_read_application(fd,session.get("tls",{}))
         if !rec.get("ok",false)||int(rec.get("type",0))!=23 { return {"ok":false,"session":session} }
         session=session.set("tls",rec.get("session",{}))
         buffer=buffer+bytes_to_str(rec.get("content",[]))
      } else {
         def part=read_socket_exact(fd,want-buffer.len)
         if part.len==0 { return {"ok":false,"session":session} }
         buffer=buffer+part
      }
   }
   {"ok":true,"data":_substr(buffer,0,want),"session":session.set("rxbuf",_substr(buffer,want,buffer.len))}
}

fn _ldap_read_message(dict session) dict {
   def firstrow=_ldap_read_exact(session,2)
   if !firstrow.get("ok",false) { return {"ok":false,"session":session} }
   session=firstrow.get("session",session)
   def first=to_str(firstrow.get("data",""))
   if first.len!=2||load8(first,0)!=48 { return {"ok":false,"session":session} }
   def lb=load8(first,1)&255
   mut length=0
   mut header=first
   if lb<128 { length=lb }
   else {
      def count=lb&127
      if count<1||count>4 { return {"ok":false,"session":session} }
      def extrarow=_ldap_read_exact(session,count)
      if !extrarow.get("ok",false) { return {"ok":false,"session":session} }
      session=extrarow.get("session",session)
      def extra=to_str(extrarow.get("data",""))
      if extra.len!=count||load8(extra,0)==0 { return {"ok":false,"session":session} }
      mut i=0
      while i<count { length=length*256+(load8(extra,i)&255) i+=1 }
      if length<128||length>LDAP_MAX_MESSAGE { return {"ok":false,"session":session} }
      header=header+extra
   }
   def bodyrow=_ldap_read_exact(session,length)
   if !bodyrow.get("ok",false) { return {"ok":false,"session":session} }
   session=bodyrow.get("session",session)
   {"ok":true,"packet":header+to_str(bodyrow.get("data","")),"session":session}
}

fn _ldap_write(dict session,str data) dict {
   def fd=int(session.get("fd",-1))
   if session.get("secure",false) {
      mut payload=str_to_bytes(data)
      def wr=tls13_write_application(fd,session.get("tls",{}),payload)
      _=zero_list(payload)
      if !wr.get("ok",false) { return {"ok":false,"session":session} }
      {"ok":true,"session":session.set("tls",wr.get("session",{}))}
   } else {
      if write_socket_all(fd,data)!=data.len { return {"ok":false,"session":session} }
      {"ok":true,"session":session}
   }
}

fn ldap_connect(str host,int port=389,int timeout_ms=10000) dict {
   def fd=socket_connect(host,port)
   if fd<0 { return {"ok":false,"error":NET_EIO,"fd":-1} }
   _=socket_set_timeout_ms(fd,timeout_ms)
   {"ok":true,"error":NET_OK,"fd":fd,"host":host,"port":port,"timeout_ms":timeout_ms,"secure":false,"tls":{},"rxbuf":"","message_id":0,"closed":false}
}

fn ldap_bind(dict session,str dn,str password) dict {
   if !session.get("secure",false) { return {"ok":false,"error":NET_EINVAL,"session":session} }
   def id=int(session.get("message_id",0))+1
   def req=ldap_bind_request(id,dn,password)
   def fd=int(session.get("fd",-1))
   if fd<0||req.len==0 { _=ldap_close(session) return {"ok":false,"error":NET_EIO,"session":session} }
   def sent=_ldap_write(session,req)
   if !sent.get("ok",false) { _=ldap_close(session) return {"ok":false,"error":NET_EIO,"session":session} }
   session=sent.get("session",session)
   def row=_ldap_read_message(session)
   if !row.get("ok",false) { _=ldap_close(session) return {"ok":false,"error":NET_EIO,"session":session} }
   session=row.get("session",session)
   mut raw=""
   if is_str(row.get("packet","")) { raw=row.get("packet","") }
   def parsed=ldap_parse_message(raw)
   if !parsed.get("ok",false)||int(parsed.get("message_id",0))!=id { _=ldap_close(session) return {"ok":false,"error":NET_EPROTO,"session":session} }
   def result=ldap_parse_result(parsed)
   session=session.set("message_id",id)
   {"ok":result.get("ok",false)&&int(result.get("result_code",-1))==0,"error":int(result.get("result_code",-1))==0?NET_OK:NET_EPROTO,"session":session,"result":result}
}

fn _ldap_search_run(dict session,int id,str request) dict {
   if !session.get("secure",false)||int(session.get("fd",-1))<0||request.len==0 { return {"ok":false,"error":NET_EINVAL,"session":session} }
   def sent=_ldap_write(session,request)
   if !sent.get("ok",false) { _=ldap_close(session) return {"ok":false,"error":NET_EIO,"session":session} }
   session=sent.get("session",session)
   mut entries=[]
   mut complete=false
   mut result={"ok":false,"error":NET_EPROTO}
   mut count=0
   while !complete&&count<1002 {
      def row=_ldap_read_message(session)
      if !row.get("ok",false) { _=ldap_close(session) return {"ok":false,"error":NET_EIO,"session":session,"entries":entries} }
      session=row.get("session",session)
      def message=ldap_parse_message(to_str(row.get("packet","")))
      if !message.get("ok",false)||int(message.get("message_id",0))!=id { _=ldap_close(session) return {"ok":false,"error":NET_EPROTO,"session":session,"entries":entries} }
      def tag=int(message.get("op_tag",0))
      if tag==0x64 {
         def entry=ldap_parse_search_entry(message)
         if !entry.get("ok",false) { _=ldap_close(session) return {"ok":false,"error":NET_EPROTO,"session":session,"entries":entries} }
         entries=entries.append(entry)
      } elif tag==0x65 {
         result=ldap_parse_result(message)
         complete=true
      } else {
         _=ldap_close(session)
         return {"ok":false,"error":NET_EPROTO,"session":session,"entries":entries}
      }
      count+=1
   }
   if !complete { _=ldap_close(session) return {"ok":false,"error":NET_EOVERFLOW,"session":session,"entries":entries} }
   session=session.set("message_id",id)
   {"ok":int(result.get("result_code",-1))==0,"error":int(result.get("result_code",-1))==0?NET_OK:NET_EPROTO,"session":session,"entries":entries,"result":result}
}

fn ldap_search(dict session,str base,str attribute,str value,list attributes=[],int scope=2) dict {
   def id=int(session.get("message_id",0))+1
   _ldap_search_run(session,id,ldap_search_request(id,base,scope,attribute,value,attributes))
}

fn ldap_search_filter(dict session,str base,str filter,list attributes=[],int scope=2) dict {
   def id=int(session.get("message_id",0))+1
   _ldap_search_run(session,id,ldap_search_filter_request(id,base,scope,filter,attributes))
}

fn ldap_starttls(dict session) dict {
   ;; LDAP StartTLS is an ExtendedRequest (OID 1.3.6.1.4.1.1466.20037).
   if session.get("secure",false) { return {"ok":false,"error":NET_EINVAL,"session":session} }
   def id=int(session.get("message_id",0))+1
   def oid=bytes_to_str([0x2b,0x06,0x01,0x04,0x01,0x8b,0x3a,0x81,0x1c,0x45])
   def request=_ldap_tlv(48,_ldap_int(id)+_ldap_tlv(0x77,_ldap_tlv(0x80,oid)))
   def fd=int(session.get("fd",-1))
   if fd<0 { return {"ok":false,"error":NET_EIO,"session":session} }
   def sent=_ldap_write(session,request)
   if !sent.get("ok",false) { return {"ok":false,"error":NET_EIO,"session":session} }
   session=sent.get("session",session)
   def response_row=_ldap_read_message(session)
   if !response_row.get("ok",false) { return {"ok":false,"error":NET_EIO,"session":session} }
   session=response_row.get("session",session)
   mut response_raw=""
   if is_str(response_row.get("packet","")) { response_raw=response_row.get("packet","") }
   def response=ldap_parse_message(response_raw)
   if !response.get("ok",false)||int(response.get("message_id",0))!=id||int(response.get("op_tag",0))!=0x78 { return {"ok":false,"error":NET_EPROTO,"session":session} }
   def result=ldap_parse_result(response)
   if !result.get("ok",false)||int(result.get("result_code",-1))!=0 { return {"ok":false,"error":NET_EPROTO,"session":session} }
   def hs=tls13_client_handshake(fd,to_str(session.get("host","")),[],"none",int(session.get("timeout_ms",10000)))
   if !hs.get("ok",false) { return {"ok":false,"error":hs.get("error",NET_EPROTO),"session":session.set("fd",-1)} }
   {"ok":true,"error":NET_OK,"session":session.set("message_id",id).set("secure",true).set("tls",hs.get("session",{}))}
}

fn ldap_close(dict session) dict {
   def fd=int(session.get("fd",-1))
   if session.get("secure",false) { _=tls13_close(fd,session.get("tls",{})) }
   elif fd>=0 { _=close_socket(fd) }
   session.set("fd",-1).set("tls",{}).set("closed",true)
}

#main {
   def msg=ldap_bind_request(1,"cn=admin","secret")
   def parsed=ldap_parse_message(msg)
   assert(parsed.get("ok",false)&&int(parsed.get("message_id",0))==1&&int(parsed.get("op_tag",0))==0x60,"LDAP bind BER message")
   assert(!ldap_ber_tlv(bytes_to_str([48,0x80]),0,2).get("ok",false),"reject indefinite BER")
   print("✓ core.os.net.ldap self-test passed")
}
