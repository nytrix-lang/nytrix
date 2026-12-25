module core.os.net.h2server(h2server_new, h2server_feed, h2server_response)
use core.os.net.h2 (h2_frame_parse, h2_frame_encode, h2_settings_parse, hpack_state_new, hpack_decode, hpack_encode)
use core.os.net.err (NET_OK, NET_EAGAIN, NET_EPROTO, NET_EOVERFLOW)
use core.os.net.bytes (net_be32)
use core.str (find, startswith)

def H2S_MAGIC=[80,82,73,32,42,32,72,84,84,80,47,50,46,48,13,10,13,10,83,77,13,10,13,10]
def H2S_MAX_BUFFER=1048576
def H2S_MAX_STREAMS=1024

fn _h2s_sub(list b,int start,int end) list<int> {
   if start<0||end<start||end>b.len { return [] }
   mut out=[]
   mut i=start
   while i<end { out=out.append(int(b[i])&255) i+=1 }
   out
}

fn _h2s_cat(list a,list b) list<int> {
   mut out=[]
   mut i=0
   while i<a.len { out=out.append(int(a[i])&255) i+=1 }
   i=0
   while i<b.len { out=out.append(int(b[i])&255) i+=1 }
   out
}

fn _h2s_flush_response(dict state) dict {
   def pending=state.get("pending_response_body",[])
   if pending.len==0 { return {"ok":true,"wire":[]} }
   def credit=min(int(state.get("send_connection_window",0)),int(state.get("send_stream_window",0)))
   if credit<=0 { return {"ok":true,"wire":[]} }
   def amount=min(min(credit,16384),pending.len)
   def last=amount==pending.len
   def stream=int(state.get("response_stream",0))
   def wire=h2_frame_encode(0,last?1:0,stream,_h2s_sub(pending,0,amount))
   state["send_connection_window"]=int(state.get("send_connection_window",0))-amount
   state["send_stream_window"]=int(state.get("send_stream_window",0))-amount
   state["pending_response_body"]=_h2s_sub(pending,amount,pending.len)
   state["response_done"]=last
   {"ok":true,"wire":wire}
}

fn _h2s_headers_fragment(list payload,int flags,int stream) dict {
   mut start=0
   mut stop=payload.len
   mut padding=0
   if (flags&8)!=0 {
      if payload.len<1 { return {"ok":false} }
      padding=int(payload[0])&255
      start=1
   }
   if (flags&32)!=0 {
      if stop-start<5+padding { return {"ok":false} }
      def dependency=((int(payload[start])&127)<<24)|((int(payload[start+1])&255)<<16)|
      ((int(payload[start+2])&255)<<8)|(int(payload[start+3])&255)
      if dependency==stream { return {"ok":false} }
      start+=5
   }
   if padding>stop-start { return {"ok":false} }
   stop-=padding
   {"ok":true,"block":_h2s_sub(payload,start,stop)}
}

fn _h2s_token_byte(int c) bool {
   (c>=97&&c<=122)||(c>=48&&c<=57)||c==33||c==35||c==36||c==37||c==38||c==39||
   c==42||c==43||c==45||c==46||c==94||c==95||c==96||c==124||c==126
}

fn _h2s_method_byte(int c) bool {
   _h2s_token_byte(c)||(c>=65&&c<=90)
}

fn _h2s_valid_request_fields(list fields) dict {
   mut regular=false
   mut method=""
   mut scheme=""
   mut path=""
   mut authority=""
   mut host_header=""
   mut seen_method=false
   mut seen_scheme=false
   mut seen_path=false
   mut seen_authority=false
   mut content_length=-1
   mut i=0
   while i<fields.len {
      def field=fields.get(i,[])
      if !is_list(field)||field.len!=2 { return {"ok":false} }
      def name=to_str(field.get(0,""))
      def value=to_str(field.get(1,""))
      if name.len==0 { return {"ok":false} }
      mut ni=0
      while ni<name.len {
         def c=load8(name,ni)&255
         if ni==0&&c==58 { ni+=1 continue }
         if !_h2s_token_byte(c) { return {"ok":false} }
         ni+=1
      }
      mut vi=0
      while vi<value.len {
         def c=load8(value,vi)&255
         if c==0||c==10||c==13||c==127||(c<32&&c!=9) { return {"ok":false} }
         vi+=1
      }
      if startswith(name,":") {
         if regular { return {"ok":false} }
         if name==":method"&&!seen_method { method=value seen_method=true }
         elif name==":scheme"&&!seen_scheme { scheme=value seen_scheme=true }
         elif name==":path"&&!seen_path { path=value seen_path=true }
         elif name==":authority"&&!seen_authority { authority=value seen_authority=true }
         else { return {"ok":false} }
      } else {
         regular=true
         if name=="connection"||name=="keep-alive"||name=="proxy-connection"||
         name=="transfer-encoding"||name=="upgrade" { return {"ok":false} }
         if name=="te"&&str.lower(value)!="trailers" { return {"ok":false} }
         if name=="host" {
            if host_header!=""&&str.lower(host_header)!=str.lower(value) { return {"ok":false} }
            host_header=value
         }
         if name=="content-length" {
            if value.len==0||value.len>18 { return {"ok":false} }
            mut parsed=0
            mut ci=0
            while ci<value.len {
               def c=load8(value,ci)&255
               if c<48||c>57 { return {"ok":false} }
               parsed=parsed*10+c-48
               if parsed>2147483647 { return {"ok":false} }
               ci+=1
            }
            if content_length>=0&&content_length!=parsed { return {"ok":false} }
            content_length=parsed
         }
      }
      i+=1
   }
   if !seen_method||method=="" { return {"ok":false} }
   mut mi=0
   while mi<method.len {
      if !_h2s_method_byte(load8(method,mi)&255) { return {"ok":false} }
      mi+=1
   }
   if host_header!=""&&str.lower(host_header)!=str.lower(authority) { return {"ok":false} }
   if method=="CONNECT" {
      if authority==""||seen_scheme||seen_path||find(authority,"@")>=0 { return {"ok":false} }
   } elif !seen_scheme||(scheme!="http"&&scheme!="https")||!seen_path||
   (path!="*"&&!startswith(path,"/"))||(path=="*"&&method!="OPTIONS")||
   authority==""||find(authority,"@")>=0 {
      return {"ok":false}
   }
   {"ok":true,"content_length":content_length}
}

fn _h2s_valid_response_fields(list fields,int body_len,int max_header_list) bool {
   if fields.len>256 { return false }
   mut total=0
   mut content_length=-1
   mut i=0
   while i<fields.len {
      def field=fields.get(i,[])
      if !is_list(field)||field.len!=2 { return false }
      def name=to_str(field.get(0,""))
      def value=to_str(field.get(1,""))
      if name.len==0||startswith(name,":") { return false }
      mut ni=0
      while ni<name.len {
         if !_h2s_token_byte(load8(name,ni)&255) { return false }
         ni+=1
      }
      mut vi=0
      while vi<value.len {
         def c=load8(value,vi)&255
         if c==0||c==10||c==13||c==127||(c<32&&c!=9) { return false }
         vi+=1
      }
      if name=="connection"||name=="keep-alive"||name=="proxy-connection"||
      name=="transfer-encoding"||name=="upgrade" { return false }
      if name=="te"&&str.lower(value)!="trailers" { return false }
      if name=="content-length" {
         if value.len==0||value.len>18 { return false }
         mut parsed=0
         mut ci=0
         while ci<value.len {
            def c=load8(value,ci)&255
            if c<48||c>57 { return false }
            parsed=parsed*10+c-48
            if parsed>2147483647 { return false }
            ci+=1
         }
         if content_length>=0&&content_length!=parsed { return false }
         content_length=parsed
      }
      total+=name.len+value.len+32
      if total>max_header_list { return false }
      i+=1
   }
   content_length<0||content_length==body_len
}

fn _h2s_content_length_matches(list fields,list body,bool end_stream) bool {
   if !end_stream { return true }
   def parsed=_h2s_valid_request_fields(fields)
   if !parsed.get("ok",false) { return false }
   int(parsed.get("content_length",-1))<0||int(parsed.get("content_length",-1))==body.len
}

fn h2server_new(int max_header_list=65536,int max_body=16777216) dict {
   def header_limit=max(0,min(max_header_list,1048576))
   def body_limit=max(0,min(max_body,67108864))
   {"preface":[],"preface_done":false,"buffer":[],"hpack":hpack_state_new(4096),
      "header_block":[],"header_is_trailers":false,"continuation":false,"first_settings":true,"max_header_list":header_limit,
      "headers":[],"headers_done":false,"trailers":[],"trailers_done":false,"stream":0,"end_stream":false,
      "body":[],"body_done":false,"max_body":body_limit,
      "recv_connection_window":65535,"recv_stream_window":65535,
      "send_connection_window":65535,"send_stream_window":65535,"peer_initial_window":65535,
      "reset":false,"goaway":false,
      "streams":dict(),"last_client_stream":0,"continuation_stream":0,
      "error":NET_OK,"closed":false}
}

fn _h2s_fail(dict state,int error) dict {
   state["closed"]=true
   state["error"]=error
   {"ok":false,"error":error,"state":state,"headers":[]}
}

fn h2server_feed(dict state,list data) dict {
   "Incrementally validate bounded client request streams and connection control frames."
   if bool(state.get("closed",false)) { return {"ok":false,"error":int(state.get("error",NET_EPROTO)),"state":state,"headers":[]} }
   if !is_list(data)||int(state.get("buffer",[]).len)+int(state.get("preface",[]).len)+data.len>H2S_MAX_BUFFER {
      return _h2s_fail(state,NET_EOVERFLOW)
   }
   mut incoming=data
   if !bool(state.get("preface_done",false)) {
      state["preface"]=_h2s_cat(state.get("preface",[]),incoming)
      def have=state["preface"]
      if have.len<H2S_MAGIC.len { return {"ok":true,"error":NET_EAGAIN,"state":state,"headers":[]} }
      if _h2s_sub(have,0,H2S_MAGIC.len)!=H2S_MAGIC { return _h2s_fail(state,NET_EPROTO) }
      state["preface_done"]=true
      incoming=_h2s_sub(have,H2S_MAGIC.len,have.len)
      state["preface"]=[]
   }
   state["buffer"]=_h2s_cat(state.get("buffer",[]),incoming)
   mut buf=state["buffer"]
   mut pos=0
   mut emitted=[]
   mut requests=[]
   mut responses=[]
   while buf.len-pos>=9 {
      def frame=h2_frame_parse(buf,pos,16384)
      if !frame.get("ok",false) {
         if int(frame.get("error",0))==NET_EAGAIN { break }
         return _h2s_fail(state,int(frame.get("error",NET_EPROTO)))
      }
      def typ=int(frame["type"])
      def flags=int(frame["flags"])
      def stream=int(frame["stream"])
      def payload=frame["payload"]
      mut active_stream=false
      mut stream_record={}
      if stream>0 && (typ==1||typ==9||typ==0||typ==3||typ==8) {
         def stream_key=to_str(stream)
         def stream_map=state.get("streams",dict())
         if stream_map.has(stream_key) {
            stream_record=stream_map.get(stream_key,{})
         } elif typ==1 {
            if bool(state.get("goaway",false))||stream<=int(state.get("last_client_stream",0)) {
               return _h2s_fail(state,NET_EPROTO)
            }
            if stream_map.len>=H2S_MAX_STREAMS { return _h2s_fail(state,NET_EOVERFLOW) }
            active_stream=true
            stream_record={"stream":stream,"header_block":[],"continuation":false,
               "headers":[],"headers_done":false,"trailers":[],"trailers_done":false,
               "header_is_trailers":false,"end_stream":false,"body":[],"body_done":false,
               "recv_stream_window":65535,"send_stream_window":int(state.get("peer_initial_window",65535)),
               "reset":false,"reset_error":0,"response_started":false,"response_done":false,
               "response_stream":stream,"pending_response_body":[]}
            state["last_client_stream"]=stream
         } else { return _h2s_fail(state,NET_EPROTO) }
         state["stream"]=stream
         state["header_block"]=stream_record.get("header_block",[])
         state["continuation"]=stream_record.get("continuation",false)
         state["headers"]=stream_record.get("headers",[])
         state["headers_done"]=stream_record.get("headers_done",false)
         state["trailers"]=stream_record.get("trailers",[])
         state["trailers_done"]=stream_record.get("trailers_done",false)
         state["header_is_trailers"]=stream_record.get("header_is_trailers",false)
         state["end_stream"]=stream_record.get("end_stream",false)
         state["body"]=stream_record.get("body",[])
         state["body_done"]=stream_record.get("body_done",false)
         state["recv_stream_window"]=stream_record.get("recv_stream_window",65535)
         state["send_stream_window"]=stream_record.get("send_stream_window",int(state.get("peer_initial_window",65535)))
         state["reset"]=stream_record.get("reset",false)
         state["reset_error"]=stream_record.get("reset_error",0)
         state["response_started"]=stream_record.get("response_started",false)
         state["response_done"]=stream_record.get("response_done",false)
         state["pending_response_body"]=stream_record.get("pending_response_body",[])
      }
      if int(state.get("continuation_stream",0))>0&&typ!=9 { return _h2s_fail(state,NET_EPROTO) }
      if bool(state.get("first_settings",false)) {
         if typ!=4 || stream!=0 || (flags&1)!=0 { return _h2s_fail(state,NET_EPROTO) }
         def settings=h2_settings_parse(payload)
         if !settings.get("ok",false) { return _h2s_fail(state,NET_EPROTO) }
         def initial=int(settings.get("settings",dict()).get("4",65535))
         state["peer_initial_window"]=initial
         state["send_stream_window"]=initial
         state["first_settings"]=false
         responses=responses+[h2_frame_encode(4,1,0,[])]
      } elif typ==4 {
         if stream!=0 || ((flags&1)!=0 && payload.len!=0) { return _h2s_fail(state,NET_EPROTO) }
         if (flags&1)==0 {
            def settings=h2_settings_parse(payload)
            if !settings.get("ok",false) { return _h2s_fail(state,NET_EPROTO) }
            def previous=int(state.get("peer_initial_window",65535))
            def initial=int(settings.get("settings",dict()).get("4",previous))
            def delta=initial-previous
            state["peer_initial_window"]=initial
            ;; This top-level value is only the default for newly opened streams.
            ;; Existing streams each carry their own flow-control window below.
            state["send_stream_window"]=initial
            mut stream_map=state.get("streams",dict())
            mut keys=stream_map.keys()
            mut key_index=0
            while key_index<keys.len {
               def key=to_str(keys[key_index])
               mut record=stream_map.get(key,{})
               def adjusted=int(record.get("send_stream_window",previous))+delta
               if adjusted>2147483647||adjusted< -2147483648 { return _h2s_fail(state,NET_EOVERFLOW) }
               record["send_stream_window"]=adjusted
               stream_map[key]=record
               key_index+=1
            }
            state["streams"]=stream_map
            responses=responses+[h2_frame_encode(4,1,0,[])]
         }
      } elif typ==6 {
         if stream!=0 || payload.len!=8 { return _h2s_fail(state,NET_EPROTO) }
         if (flags&1)==0 { responses=responses+[h2_frame_encode(6,1,0,payload)] }
      } elif typ==2 {
         if stream==0||payload.len!=5 { return _h2s_fail(state,NET_EPROTO) }
         def dependency=net_be32(payload,0)&0x7fffffff
         if dependency==stream { return _h2s_fail(state,NET_EPROTO) }
      } elif typ==1 {
         if bool(state.get("continuation",false))||stream<=0||(stream&1)==0 {
            return _h2s_fail(state,NET_EPROTO)
         }
         def is_trailers=bool(state.get("headers_done",false))
         if is_trailers && (bool(state.get("end_stream",false))||bool(state.get("trailers_done",false))||(flags&1)==0) {
            return _h2s_fail(state,NET_EPROTO)
         }
         def fragment=_h2s_headers_fragment(payload,flags,stream)
         if !fragment.get("ok",false) { return _h2s_fail(state,NET_EPROTO) }
         state["header_block"]=fragment.get("block",[])
         state["header_is_trailers"]=is_trailers
         state["stream"]=stream
         state["end_stream"]=(flags&1)!=0
         state["body_done"]=(flags&1)!=0
         if (flags&4)!=0 {
            def decoded=hpack_decode(state["hpack"],state["header_block"],int(state["max_header_list"]))
            if !decoded.get("ok",false) { return _h2s_fail(state,int(decoded.get("error",NET_EPROTO))) }
            state["hpack"]=decoded.get("state",state["hpack"])
            def fields=decoded.get("fields",[])
            if is_trailers {
               mut ti=0
               while ti<fields.len {
                  def field=fields.get(ti,[])
                  if !is_list(field)||field.len!=2||startswith(to_str(field.get(0,"")),":") {
                     return _h2s_fail(state,NET_EPROTO)
                  }
                  ti+=1
               }
               if !_h2s_content_length_matches(state.get("headers",[]),state.get("body",[]),true) {
                  return _h2s_fail(state,NET_EPROTO)
               }
               state["trailers"]=fields
               state["trailers_done"]=true
               requests=requests.append({"stream":stream,"trailers":fields,"end_stream":true})
            } else {
               def valid_fields=_h2s_valid_request_fields(fields)
               if !valid_fields.get("ok",false) { return _h2s_fail(state,NET_EPROTO) }
               if bool(state.get("end_stream",false))&&int(valid_fields.get("content_length",-1))>0 {
                  return _h2s_fail(state,NET_EPROTO)
               }
               state["headers"]=fields
               state["headers_done"]=true
               emitted=fields
               requests=requests.append({"stream":stream,"headers":emitted,"end_stream":state.get("end_stream",false)})
            }
         } else { state["continuation"]=true state["continuation_stream"]=stream }
      } elif typ==9 {
         if int(state.get("continuation_stream",0))!=stream { return _h2s_fail(state,NET_EPROTO) }
         state["header_block"]=_h2s_cat(state["header_block"],payload)
         if (flags&4)!=0 {
            def decoded=hpack_decode(state["hpack"],state["header_block"],int(state["max_header_list"]))
            if !decoded.get("ok",false) { return _h2s_fail(state,int(decoded.get("error",NET_EPROTO))) }
            state["hpack"]=decoded.get("state",state["hpack"])
            def fields=decoded.get("fields",[])
            if bool(state.get("header_is_trailers",false)) {
               mut ti=0
               while ti<fields.len {
                  def field=fields.get(ti,[])
                  if !is_list(field)||field.len!=2||startswith(to_str(field.get(0,"")),":") {
                     return _h2s_fail(state,NET_EPROTO)
                  }
                  ti+=1
               }
               if !_h2s_content_length_matches(state.get("headers",[]),state.get("body",[]),true) {
                  return _h2s_fail(state,NET_EPROTO)
               }
               state["trailers"]=fields
               state["trailers_done"]=true
               requests=requests.append({"stream":stream,"trailers":fields,"end_stream":true})
            } else {
               def valid_fields=_h2s_valid_request_fields(fields)
               if !valid_fields.get("ok",false) { return _h2s_fail(state,NET_EPROTO) }
               if bool(state.get("end_stream",false))&&int(valid_fields.get("content_length",-1))>0 {
                  return _h2s_fail(state,NET_EPROTO)
               }
               state["headers"]=fields
               state["headers_done"]=true
               emitted=fields
               requests=requests.append({"stream":stream,"headers":emitted,"end_stream":state.get("end_stream",false)})
            }
            state["continuation"]=false
            state["continuation_stream"]=0
         }
      } elif typ==0 {
         if stream<=0||(stream&1)==0||!bool(state.get("headers_done",false))||
         stream!=int(state.get("stream",0))||bool(state.get("end_stream",false)) {
            return _h2s_fail(state,NET_EPROTO)
         }
         mut start=0
         mut stop=payload.len
         mut padding=0
         if (flags&8)!=0 {
            if payload.len==0 { return _h2s_fail(state,NET_EPROTO) }
            padding=int(payload[0])&255
            start=1
         }
         if padding>stop-start { return _h2s_fail(state,NET_EPROTO) }
         stop-=padding
         def flow_bytes=payload.len
         if flow_bytes>int(state.get("recv_connection_window",0))||flow_bytes>int(state.get("recv_stream_window",0)) {
            return _h2s_fail(state,NET_EOVERFLOW)
         }
         def body=_h2s_sub(payload,start,stop)
         if int(state.get("body",[]).len)+body.len>int(state.get("max_body",0)) { return _h2s_fail(state,NET_EOVERFLOW) }
         state["recv_connection_window"]=int(state.get("recv_connection_window",0))-flow_bytes
         state["recv_stream_window"]=int(state.get("recv_stream_window",0))-flow_bytes
         state["body"]=_h2s_cat(state.get("body",[]),body)
         state["end_stream"]=(flags&1)!=0
         state["body_done"]=(flags&1)!=0
         if bool(state.get("end_stream",false))&&
         !_h2s_content_length_matches(state.get("headers",[]),state.get("body",[]),true) {
            return _h2s_fail(state,NET_EPROTO)
         }
      } elif typ==3 {
         if stream<=0||payload.len!=4||stream!=int(state.get("stream",0))||
         !bool(state.get("headers_done",false))||bool(state.get("end_stream",false)) {
            return _h2s_fail(state,NET_EPROTO)
         }
         state["reset"]=true
         state["reset_error"]=net_be32(payload,0)
         state["end_stream"]=true
      } elif typ==7 {
         if stream!=0||payload.len<8 { return _h2s_fail(state,NET_EPROTO) }
         state["goaway"]=true
         state["goaway_last_stream"]=net_be32(payload,0)&0x7fffffff
         state["goaway_error"]=net_be32(payload,4)
      } elif typ==8 {
         if payload.len!=4 { return _h2s_fail(state,NET_EPROTO) }
         def increment=net_be32(payload,0)&0x7fffffff
         if increment==0 { return _h2s_fail(state,NET_EPROTO) }
         if stream==0 {
            if int(state.get("send_connection_window",65535))+increment>2147483647 { return _h2s_fail(state,NET_EOVERFLOW) }
            state["send_connection_window"]=int(state.get("send_connection_window",65535))+increment
         } elif stream==int(state.get("stream",0)) {
            if int(state.get("send_stream_window",65535))+increment>2147483647 { return _h2s_fail(state,NET_EOVERFLOW) }
            state["send_stream_window"]=int(state.get("send_stream_window",65535))+increment
         } else { return _h2s_fail(state,NET_EPROTO) }
         if stream==0 {
            def pending_stream=int(state.get("response_stream",0))
            def stream_map=state.get("streams",dict())
            def pending_record=stream_map.get(to_str(pending_stream),{})
            state["pending_response_body"]=pending_record.get("pending_response_body",[])
            state["send_stream_window"]=pending_record.get("send_stream_window",int(state.get("peer_initial_window",65535)))
         }
         if (stream==0||stream==int(state.get("response_stream",0))) && int(state.get("pending_response_body",[]).len)>0 {
            def resumed=_h2s_flush_response(state)
            if resumed.get("wire",[]).len>0 { responses=responses+[resumed["wire"]] }
            if stream==0 {
               def response_stream=int(state.get("response_stream",0))
               mut stream_map=state.get("streams",dict())
               mut record=stream_map.get(to_str(response_stream),{})
               record["send_stream_window"]=state.get("send_stream_window",65535)
               record["pending_response_body"]=state.get("pending_response_body",[])
               record["response_done"]=state.get("response_done",false)
               stream_map[to_str(response_stream)]=record
               state["streams"]=stream_map
            }
         }
      } elif typ==5 {
         return _h2s_fail(state,NET_EPROTO)
      } else {
         ;; RFC 9113 §5.5 requires unknown extension frame types to be ignored.
         if typ<10||typ>255 { return _h2s_fail(state,NET_EPROTO) }
      }
      if stream>0 && (typ==1||typ==9||typ==0||typ==3||typ==8) {
         stream_record={"stream":stream,"header_block":state.get("header_block",[]),
            "continuation":state.get("continuation",false),"headers":state.get("headers",[]),
            "headers_done":state.get("headers_done",false),"trailers":state.get("trailers",[]),
            "trailers_done":state.get("trailers_done",false),"header_is_trailers":state.get("header_is_trailers",false),
            "end_stream":state.get("end_stream",false),"body":state.get("body",[]),"body_done":state.get("body_done",false),
            "recv_stream_window":state.get("recv_stream_window",65535),
            "send_stream_window":state.get("send_stream_window",65535),"reset":state.get("reset",false),
            "reset_error":state.get("reset_error",0),"response_started":state.get("response_started",false),
            "response_done":state.get("response_done",false),"pending_response_body":state.get("pending_response_body",[])}
         mut stream_map=state.get("streams",dict())
         stream_map[to_str(stream)]=stream_record
         state["streams"]=stream_map
      }
      pos=int(frame["consumed"])
   }
   state["buffer"]=_h2s_sub(buf,pos,buf.len)
   {"ok":true,"error":NET_OK,"state":state,"headers":emitted,"requests":requests,
      "body":state.get("body",[]),"responses":responses}
}

fn h2server_response(dict state,int stream,int status=200,list headers=[],list body=[]) dict {
   "Encode one bounded response for a decoded request stream. Returns updated HPACK state and wire frames."
   if bool(state.get("closed",false))||stream<1||(stream&1)==0||stream>2147483647||
   body.len>H2S_MAX_BUFFER||status<200||status>599||
   !_h2s_valid_response_fields(headers,body.len,int(state.get("max_header_list",65536))) {
      return {"ok":false,"error":NET_EPROTO}
   }
   def stream_key=to_str(stream)
   def stream_map=state.get("streams",dict())
   mut pending_keys=stream_map.keys()
   mut pending_index=0
   while pending_index<pending_keys.len {
      def pending_record=stream_map.get(to_str(pending_keys[pending_index]),{})
      if int(pending_record.get("pending_response_body",[]).len)>0 {
         return {"ok":false,"error":NET_EPROTO}
      }
      pending_index+=1
   }
   def stream_record=stream_map.get(stream_key,{})
   if !stream_map.has(stream_key) { return {"ok":false,"error":NET_EPROTO} }
   state["stream"]=stream
   state["headers_done"]=stream_record.get("headers_done",false)
   state["end_stream"]=stream_record.get("end_stream",false)
   state["response_started"]=stream_record.get("response_started",false)
   state["response_done"]=stream_record.get("response_done",false)
   state["send_stream_window"]=stream_record.get("send_stream_window",int(state.get("peer_initial_window",65535)))
   state["pending_response_body"]=stream_record.get("pending_response_body",[])
   if !bool(state.get("headers_done",false))||bool(state.get("response_started",false)) {
      return {"ok":false,"error":NET_EPROTO}
   }
   mut fields=[[":status",to_str(status)]]
   mut i=0
   while i<headers.len { fields=fields.append(headers[i]) i+=1 }
   def encoded=hpack_encode(state.get("response_hpack",hpack_state_new(4096)),fields)
   if !encoded.get("ok",false) { return {"ok":false,"error":NET_EPROTO} }
   mut out=h2_frame_encode(1,4|(body.len==0?1:0),stream,encoded.get("block",[]))
   state["response_hpack"]=encoded.get("state",{})
   state["response_started"]=true
   state["response_stream"]=stream
   state["pending_response_body"]=body
   state["response_done"]=body.len==0
   if body.len>0 {
      def sent=_h2s_flush_response(state)
      if sent.get("wire",[]).len>0 { out=_h2s_cat(out,sent["wire"]) }
   }
   stream_record["response_started"]=true
   stream_record["response_done"]=state.get("response_done",false)
   stream_record["send_stream_window"]=state.get("send_stream_window",65535)
   stream_record["pending_response_body"]=state.get("pending_response_body",[])
   stream_map[stream_key]=stream_record
   state["streams"]=stream_map
   {"ok":true,"error":NET_OK,"state":state,"wire":out}
}

#line 1 "/home/e/nytrix/core/os/net/h3.ny"

;; Keywords: net http3 rfc9114 qpack headers frames
;; Bounded HTTP/3 frames with static and stateful dynamic QPACK support.
;; Keep HTTP/3 stream framing separate from QUIC packet recovery and TLS key state;
;; QPACK encoder/decoder stream instructions update connection-scoped table state.
;; References:
;; - core.os.net
;; - RFC 9114
;; - RFC 9204
