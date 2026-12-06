;; Keywords: net sftp rfc4254 file transfer packet codec
;; SFTP v3 packet framing and request/status codecs for an authenticated SSH channel.
;; References:
;; - core.os.net
;; - core.os.net.ssh
module core.os.net.sftp(sftp_parse_packet, sftp_init_packet, sftp_request_packet,
   sftp_open_request, sftp_read_request, sftp_write_request, sftp_close_request,
   sftp_parse_status, sftp_parse_handle, sftp_parse_data, sftp_string,
   sftp_start, sftp_client_open, sftp_client_read, sftp_client_write,
   sftp_client_close, sftp_download_file, sftp_upload_file, sftp_shutdown)
use core
use core.math.bin (bytes_to_str)
use core.os.net.err (NET_OK, NET_EPROTO, NET_EOVERFLOW, NET_EAGAIN)
use core.os.net.ssh (ssh_channel_open_session, ssh_channel_request,
   ssh_channel_write, ssh_channel_read, ssh_channel_close)

def SFTP_MAX_PACKET=16777216

fn _sftp_u32(int n) str { bytes_to_str([(n>>24)&255,(n>>16)&255,(n>>8)&255,n&255]) }

fn _sftp_be32(str s,int p) int { ((load8(s,p)&255)<<24)|((load8(s,p+1)&255)<<16)|((load8(s,p+2)&255)<<8)|(load8(s,p+3)&255) }

fn sftp_string(str s) str { _sftp_u32(s.len)+s }

fn sftp_parse_packet(str packet) dict {
   if packet.len<5||packet.len>SFTP_MAX_PACKET+4 { return {"ok":false,"error":NET_EPROTO} }
   def n=_sftp_be32(packet,0)
   if n<1||n>SFTP_MAX_PACKET||n+4!=packet.len { return {"ok":false,"error":n>SFTP_MAX_PACKET?NET_EOVERFLOW:NET_EPROTO} }
   {"ok":true,"error":NET_OK,"length":n,"type":load8(packet,4)&255,
      "body":slice(packet,5,packet.len,1),"raw":packet,"remainder":""}
}

fn sftp_init_packet(int version=3) str {
   if version<3||version>6 { return "" }
   def body=bytes_to_str([1])+_sftp_u32(version)
   _sftp_u32(body.len)+body
}

fn sftp_request_packet(int typ,int request_id,str body="") str {
   if typ<3||typ>20||request_id<1||request_id>2147483647 { return "" }
   def payload=bytes_to_str([typ&255])+_sftp_u32(request_id)+body
   if payload.len>SFTP_MAX_PACKET { return "" }
   _sftp_u32(payload.len)+payload
}

fn _sftp_u64(int n) str {
   if n<0 { return "" }
   def high=n/4294967296
   def low=n-high*4294967296
   _sftp_u32(high)+_sftp_u32(low)
}

fn sftp_open_request(int request_id,str path,int flags=1) str {
   if path.len==0||path.len>65535||flags<1||flags>123||(flags&~123)!=0 { return "" }
   sftp_request_packet(3,request_id,sftp_string(path)+_sftp_u32(flags)+_sftp_u32(0))
}

fn sftp_read_request(int request_id,str handle,int offset,int length) str {
   def off=_sftp_u64(offset)
   if handle.len==0||handle.len>65535||off.len!=8||length<1||length>16777216 { return "" }
   sftp_request_packet(5,request_id,sftp_string(handle)+off+_sftp_u32(length))
}

fn sftp_write_request(int request_id,str handle,int offset,str data) str {
   def off=_sftp_u64(offset)
   if handle.len==0||handle.len>65535||off.len!=8||data.len>16777216 { return "" }
   sftp_request_packet(6,request_id,sftp_string(handle)+off+sftp_string(data))
}

fn sftp_close_request(int request_id,str handle) str {
   if handle.len==0||handle.len>65535 { return "" }
   sftp_request_packet(4,request_id,sftp_string(handle))
}

fn sftp_parse_status(dict packet) dict {
   if !packet.get("ok",false)||int(packet.get("type",0))!=101 { return {"ok":false,"error":NET_EPROTO} }
   mut raw=""
   if is_str(packet.get("raw","")) { raw=packet.get("raw","") }
   if raw.len<13 { return {"ok":false,"error":NET_EPROTO} }
   def code=_sftp_be32(raw,9)
   if code>8 { return {"ok":false,"error":NET_EPROTO} }
   {"ok":true,"error":NET_OK,"status":code,"request_id":_sftp_be32(raw,5)}
}

fn sftp_parse_handle(dict packet) dict {
   if !packet.get("ok",false)||int(packet.get("type",0))!=102 { return {"ok":false,"error":NET_EPROTO} }
   def raw=to_str(packet.get("raw",""))
   if raw.len<13 { return {"ok":false,"error":NET_EPROTO} }
   def n=_sftp_be32(raw,9)
   if n<1||n>65535||13+n!=raw.len { return {"ok":false,"error":NET_EPROTO} }
   {"ok":true,"error":NET_OK,"request_id":_sftp_be32(raw,5),"handle":slice(raw,13,13+n,1)}
}

fn sftp_parse_data(dict packet) dict {
   if !packet.get("ok",false)||int(packet.get("type",0))!=103 { return {"ok":false,"error":NET_EPROTO} }
   def raw=to_str(packet.get("raw",""))
   if raw.len<13 { return {"ok":false,"error":NET_EPROTO} }
   def n=_sftp_be32(raw,9)
   if n>16777216||13+n!=raw.len { return {"ok":false,"error":NET_EPROTO} }
   {"ok":true,"error":NET_OK,"request_id":_sftp_be32(raw,5),"data":slice(raw,13,13+n,1)}
}

fn _sftp_as_bytes(str value) list<int> {
   mut out=[]
   mut i=0
   while i<value.len { out=out.append(load8(value,i)&255) i+=1 }
   out
}

fn _sftp_status_ok(dict packet,int request_id) bool {
   def status=sftp_parse_status(packet)
   status.get("ok",false)&&int(status.get("request_id",-1))==request_id&&int(status.get("status",-1))==0
}

fn _sftp_read_packet(dict session) dict {
   mut buffer=to_str(session.get("sftp_rx",""))
   mut tries=0
   while tries<512 {
      if buffer.len>=4 {
         def length=_sftp_be32(buffer,0)
         if length<1||length>SFTP_MAX_PACKET { return {"ok":false,"error":NET_EOVERFLOW,"session":session} }
         if buffer.len>=length+4 {
            def packet=sftp_parse_packet(slice(buffer,0,length+4,1))
            if !packet.get("ok",false) { return {"ok":false,"error":NET_EPROTO,"session":session} }
            session=session.set("sftp_rx",slice(buffer,length+4,buffer.len,1))
            return {"ok":true,"error":NET_OK,"packet":packet,"session":session}
         }
      }
      def read=ssh_channel_read(session,32768)
      if !read.get("ok",false) { return {"ok":false,"error":int(read.get("error",NET_EPROTO)),"stage":read.get("stage","sftp-channel-read"),"session":read.get("session",session)} }
      session=read.get("session",session)
      def data=read.get("data",[])
      if data.len==0 { return {"ok":false,"error":NET_EPROTO,"session":session} }
      buffer=buffer+bytes_to_str(data)
      if buffer.len>SFTP_MAX_PACKET+4 { return {"ok":false,"error":NET_EOVERFLOW,"session":session} }
      session=session.set("sftp_rx",buffer)
      tries+=1
   }
   {"ok":false,"error":NET_EAGAIN,"session":session}
}

fn _sftp_exchange(dict session,str request,int request_id,int expected_type) dict {
   if request.len<9||request.len>SFTP_MAX_PACKET+4 { return {"ok":false,"error":NET_EPROTO,"session":session} }
   def sent=ssh_channel_write(session,_sftp_as_bytes(request))
   if !sent.get("ok",false) { return {"ok":false,"error":int(sent.get("error",NET_EPROTO)),"session":sent.get("session",session)} }
   session=sent.get("session",session)
   def received=_sftp_read_packet(session)
   if !received.get("ok",false) { return received }
   session=received.get("session",session)
   def packet=received.get("packet",{})
   def typ=int(packet.get("type",0))
   def raw=to_str(packet.get("raw",""))
   if raw.len<9||_sftp_be32(raw,5)!=request_id||(typ!=expected_type&&typ!=101) {
      return {"ok":false,"error":NET_EPROTO,"stage":"sftp-response-mismatch","session":session}
   }
   if typ==101 {
      def status=sftp_parse_status(packet)
      def code=int(status.get("status",-1))
      return {"ok":status.get("ok",false)&&code==0,"error":code==0?NET_OK:NET_EPROTO,"status":code,"request_id":request_id,"packet":packet,"session":session}
   }
   {"ok":true,"error":NET_OK,"request_id":request_id,"packet":packet,"session":session}
}

fn sftp_start(dict session) dict {
   if !session.get("authenticated",false)||!session.get("secure",false) { return {"ok":false,"error":NET_EPROTO,"stage":"sftp-authentication-required","session":session} }
   def opened=ssh_channel_open_session(session)
   if !opened.get("ok",false) { return opened }
   session=opened.get("session",session)
   mut sub=[]
   mut i=0
   def subsystem=sftp_string("sftp")
   while i<subsystem.len { sub=sub.append(load8(subsystem,i)&255) i+=1 }
   def requested=ssh_channel_request(session,"subsystem",true,sub)
   if !requested.get("ok",false) { return {"ok":false,"error":int(requested.get("error",NET_EPROTO)),"stage":"sftp-subsystem","session":requested.get("session",session)} }
   session=requested.get("session",session)
   session=session.set("sftp_rx","").set("sftp_request_id",1)
   def init=sftp_init_packet()
   mut init_bytes=[]
   i=0
   while i<init.len { init_bytes=init_bytes.append(load8(init,i)&255) i+=1 }
   def sent=ssh_channel_write(session,init_bytes)
   if !sent.get("ok",false) { return {"ok":false,"error":NET_EPROTO,"stage":"sftp-init-send","session":session} }
   session=sent.get("session",session)
   def received=_sftp_read_packet(session)
   if !received.get("ok",false) { return received }
   session=received.get("session",session)
   def version=received.get("packet",{})
   def raw=to_str(version.get("raw",""))
   if int(version.get("type",0))!=2||raw.len!=9||_sftp_be32(raw,5)<3||_sftp_be32(raw,5)>6 {
      return {"ok":false,"error":NET_EPROTO,"stage":"sftp-version","session":session}
   }
   {"ok":true,"error":NET_OK,"version":_sftp_be32(raw,5),"session":session.set("sftp_ready",true)}
}

fn sftp_client_open(dict session,str path,int flags=1) dict {
   if !session.get("sftp_ready",false)||path.len==0||path.len>65535 { return {"ok":false,"error":NET_EPROTO,"session":session} }
   def id=int(session.get("sftp_request_id",1))
   def result=_sftp_exchange(session,sftp_open_request(id,path,flags),id,102)
   session=result.get("session",session)
   session=session.set("sftp_request_id",id+1)
   if !result.get("ok",false) { return {"ok":false,"error":result.get("error",NET_EPROTO),"status":result.get("status",-1),"session":session} }
   def handle=sftp_parse_handle(result.get("packet",{}))
   if !handle.get("ok",false) { return {"ok":false,"error":NET_EPROTO,"session":session} }
   {"ok":true,"error":NET_OK,"handle":handle.get("handle",""),"session":session}
}

fn sftp_client_read(dict session,str handle,int offset,int length=32768) dict {
   if !session.get("sftp_ready",false) { return {"ok":false,"error":NET_EPROTO,"session":session} }
   def id=int(session.get("sftp_request_id",1))
   def result=_sftp_exchange(session,sftp_read_request(id,handle,offset,length),id,103)
   session=result.get("session",session)
   session=session.set("sftp_request_id",id+1)
   if int(result.get("status",-1))>=0 {
      if int(result.get("status",-1))==1 { return {"ok":true,"error":NET_OK,"eof":true,"data":"","session":session} }
      return {"ok":false,"error":result.get("error",NET_EPROTO),"status":result.get("status",-1),"session":session}
   }
   if !result.get("ok",false) { return {"ok":false,"error":result.get("error",NET_EPROTO),"session":session} }
   def data=sftp_parse_data(result.get("packet",{}))
   if !data.get("ok",false) { return {"ok":false,"error":NET_EPROTO,"session":session} }
   {"ok":true,"error":NET_OK,"eof":false,"data":data.get("data",""),"session":session}
}

fn sftp_client_write(dict session,str handle,int offset,str data) dict {
   if !session.get("sftp_ready",false) { return {"ok":false,"error":NET_EPROTO,"session":session} }
   def id=int(session.get("sftp_request_id",1))
   def result=_sftp_exchange(session,sftp_write_request(id,handle,offset,data),id,0)
   session=result.get("session",session)
   session=session.set("sftp_request_id",id+1)
   if !result.get("ok",false)||int(result.get("status",-1))!=0 { return {"ok":false,"error":result.get("error",NET_EPROTO),"status":result.get("status",-1),"session":session} }
   {"ok":true,"error":NET_OK,"session":session}
}

fn sftp_client_close(dict session,str handle) dict {
   if !session.get("sftp_ready",false) { return {"ok":false,"error":NET_EPROTO,"session":session} }
   def id=int(session.get("sftp_request_id",1))
   def result=_sftp_exchange(session,sftp_close_request(id,handle),id,0)
   session=result.get("session",session)
   session=session.set("sftp_request_id",id+1)
   if !result.get("ok",false)||int(result.get("status",-1))!=0 { return {"ok":false,"error":result.get("error",NET_EPROTO),"status":result.get("status",-1),"session":session} }
   {"ok":true,"error":NET_OK,"session":session}
}

fn sftp_download_file(dict session,str path,int max_bytes=67108864) dict {
   if max_bytes<1||max_bytes>1073741824 { return {"ok":false,"error":NET_EOVERFLOW,"session":session} }
   def opened=sftp_client_open(session,path,1)
   if !opened.get("ok",false) { return opened }
   session=opened.get("session",session)
   def handle=to_str(opened.get("handle",""))
   mut output=""
   mut offset=0
   mut complete=false
   while !complete&&offset<=max_bytes {
      def request_len=offset<max_bytes?(offset+30000<max_bytes?30000:max_bytes-offset):1
      def row=sftp_client_read(session,handle,offset,request_len)
      if !row.get("ok",false) { def closed=sftp_client_close(row.get("session",session),handle) return {"ok":false,"error":row.get("error",NET_EPROTO),"session":closed.get("session",session)} }
      session=row.get("session",session)
      if row.get("eof",false) { complete=true }
      else {
         def chunk=to_str(row.get("data",""))
         if chunk.len==0||offset+chunk.len>max_bytes { def closed=sftp_client_close(session,handle) return {"ok":false,"error":NET_EOVERFLOW,"session":closed.get("session",session)} }
         output=output+chunk
         offset+=chunk.len
      }
   }
   def closed=sftp_client_close(session,handle)
   if !closed.get("ok",false) { return {"ok":false,"error":closed.get("error",NET_EPROTO),"session":closed.get("session",session)} }
   if !complete { return {"ok":false,"error":NET_EOVERFLOW,"session":closed.get("session",session)} }
   {"ok":true,"error":NET_OK,"data":output,"session":closed.get("session",session)}
}

fn sftp_upload_file(dict session,str path,str data) dict {
   if data.len>67108864 { return {"ok":false,"error":NET_EOVERFLOW,"session":session} }
   def opened=sftp_client_open(session,path,26)
   if !opened.get("ok",false) { return opened }
   session=opened.get("session",session)
   def handle=to_str(opened.get("handle",""))
   mut offset=0
   while offset<data.len {
      ;; Leave space for the SFTP WRITE fields inside SSH channel max-packet.
      def end=offset+24000<data.len?offset+24000:data.len
      def written=sftp_client_write(session,handle,offset,slice(data,offset,end,1))
      session=written.get("session",session)
      if !written.get("ok",false) { def closed=sftp_client_close(session,handle) return {"ok":false,"error":written.get("error",NET_EPROTO),"session":closed.get("session",session)} }
      offset=end
   }
   def closed=sftp_client_close(session,handle)
   if !closed.get("ok",false) { return {"ok":false,"error":closed.get("error",NET_EPROTO),"session":closed.get("session",session)} }
   {"ok":true,"error":NET_OK,"bytes_written":offset,"session":closed.get("session",session)}
}

fn sftp_shutdown(dict session) dict {
   def result=ssh_channel_close(session)
   mut dict updated=result.get("session",session)
   updated=updated.set("sftp_ready",false).set("sftp_rx","")
   {"ok":result.get("ok",false),"error":result.get("error",NET_EPROTO),"session":updated}
}

#main {
   def init=sftp_parse_packet(sftp_init_packet())
   assert(init.get("ok",false)&&int(init.get("type",0))==1,"SFTP INIT framing")
   assert(int(sftp_parse_packet(sftp_open_request(1,"/tmp/file",3)).get("type",0))==3,"SFTP OPEN request framing")
   assert(int(sftp_parse_packet(sftp_read_request(2,"handle",0,4096)).get("type",0))==5,"SFTP READ request framing")
   assert(int(sftp_parse_packet(sftp_write_request(3,"handle",4096,"data")).get("type",0))==6,"SFTP WRITE request framing")
   assert(int(sftp_parse_packet(sftp_close_request(4,"handle")).get("type",0))==4,"SFTP CLOSE request framing")
   print("✓ core.os.net.sftp codec self-test passed")
}
