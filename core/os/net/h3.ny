;; Keywords: net http3 rfc9114 qpack headers frames
;; Bounded HTTP/3 frames with static and stateful dynamic QPACK support.
;; Keep HTTP/3 stream framing separate from QUIC packet recovery and TLS key state;
;; QPACK encoder/decoder stream instructions update connection-scoped table state.
;; References:
;; - core.os.net
;; - RFC 9114
;; - RFC 9204
module core.os.net.h3(h3_encode_frame, h3_parse_frame, h3_settings_encode,
   h3_settings_parse, h3_qpack_encode_headers, h3_qpack_decode_headers,
   h3_encode_request, h3_response_new, h3_response_feed,
   h3_encode_request_qpack, h3_response_feed_qpack,
   h3_qpack_encoder_stream, h3_qpack_decoder_stream)
use core
use core.str (lower)
use core.math.bin (bytes_to_str)
use core.os.net.quic (quic_varint_encode, quic_varint_decode)
use core.os.net.qpack (qpack_static_entry, qpack_huffman_encode,
   qpack_huffman_decode, qpack_string_encode,
   qpack_encode_field_section, qpack_decode_field_section,
   qpack_apply_encoder_stream, qpack_drain_encoder_stream,
   qpack_drain_decoder_stream)
use core.os.net.err (NET_OK, NET_EINVAL, NET_EPROTO, NET_EOVERFLOW, NET_EAGAIN)

def H3_MAX_FRAME=16777216
def H3_MAX_FIELD_SECTION=65536

fn _h3_join(str left,str right) str {
   mut raw=[]
   mut i=0
   while i<left.len { raw=raw.append(load8(left,i)&255) i+=1 }
   i=0
   while i<right.len { raw=raw.append(load8(right,i)&255) i+=1 }
   bytes_to_str(raw)
}

fn _h3_sub(str input,int start,int end) str {
   if start<0||end>input.len||start>end { return "" }
   mut raw=[]
   mut i=start
   while i<end { raw=raw.append(load8(input,i)&255) i+=1 }
   bytes_to_str(raw)
}

fn h3_encode_frame(int typ,str payload) str {
   if typ<0||payload.len>H3_MAX_FRAME { return "" }
   def t=quic_varint_encode(typ)
   def n=quic_varint_encode(payload.len)
   if t.len==0||n.len==0 { return "" }
   _h3_join(_h3_join(t,n),payload)
}

fn h3_parse_frame(str stream,int pos=0,int max_frame=H3_MAX_FRAME) dict {
   def typ=quic_varint_decode(stream,pos)
   if !typ.get("ok",false) { return typ }
   def len=quic_varint_decode(stream,int(typ.get("next",0)))
   if !len.get("ok",false) { return len }
   def size=int(len.get("value",0))
   def start=int(len.get("next",0))
   if size<0||size>max_frame { return {"ok":false,"error":NET_EOVERFLOW} }
   if start+size>stream.len { return {"ok":false,"error":NET_EAGAIN,"needed":start+size} }
   {"ok":true,"error":NET_OK,"type":typ.get("value",0),"length":size,
      "payload":_h3_sub(stream,start,start+size),"consumed":start+size}
}

fn _h3_prefixed_int(int value,int prefix_bits,int high_bits=0) str {
   if value<0||prefix_bits<1||prefix_bits>7 { return "" }
   def limit=(1<<prefix_bits)-1
   if value<limit { return bytes_to_str([high_bits|value]) }
   mut out=bytes_to_str([high_bits|limit])
   mut rem=value-limit
   while rem>=128 { out=_h3_join(out,bytes_to_str([(rem&127)|128])) rem=rem/128 }
   _h3_join(out,bytes_to_str([rem&127]))
}

fn _h3_header_name_safe(str name) bool {
   if name.len==0||name.len>65535||lower(name)!=name { return false }
   mut i=0
   while i<name.len {
      def c=load8(name,i)
      ;; ':' is legal only as the pseudo-header prefix, never inside a name.
      if !((c>=97&&c<=122)||(c>=48&&c<=57)||c==45||c==95||c==46||(c==58&&i==0)) { return false }
      i+=1
   }
   true
}

fn _h3_header_field(str name,str value) str {
   if !_h3_header_name_safe(name)||value.len>65535 { return "" }
   mut i=0
   while i<value.len { def c=load8(value,i) if c<32&&c!=9||c==127 { return "" } i+=1 }
   def encoded_name=qpack_huffman_encode(name)
   def use_name_huffman=encoded_name.len>0&&encoded_name.len<name.len
   def name_bytes=use_name_huffman?bytes_to_str(encoded_name):name
   def encoded_name_len=use_name_huffman?encoded_name.len:name.len
   ;; Literal field line with literal name, N=0 and Huffman selected by size.
   mut out=_h3_join(_h3_prefixed_int(encoded_name_len,3,32|(use_name_huffman?8:0)),name_bytes)
   out=_h3_join(out,bytes_to_str(qpack_string_encode(value,true)))
   out
}

fn _h3_static_exact(str name,str value) int {
   mut i=0
   while i<99 {
      def entry=qpack_static_entry(i)
      if to_str(entry.get("name",""))==name&&to_str(entry.get("value",""))==value { return i }
      i+=1
   }
   -1
}

fn h3_qpack_encode_headers(str method,str scheme,str authority,str path,list headers=[]) str {
   if method.len==0||authority.len==0||path.len==0||headers.len>128 { return "" }
   mut block=bytes_to_str([0,0])
   mut fields=[{ "name":":method", "value":method },{ "name":":scheme", "value":scheme },
      { "name":":authority", "value":authority },{ "name":":path", "value":path }]
   mut i=0
   while i<headers.len { fields=fields.append(headers[i]) i+=1 }
   i=0
   while i<fields.len {
      def row=fields.get(i,{})
      if !is_dict(row) { return "" }
      def name=lower(to_str(row.get("name","")))
      def value=to_str(row.get("value",""))
      def static_index=_h3_static_exact(name,value)
      def field=static_index>=0?_h3_prefixed_int(static_index,6,192):_h3_header_field(name,value)
      if field.len==0 { return "" }
      block=_h3_join(block,field)
      i+=1
   }
   block
}

fn _h3_read_prefixed_int(str input,int pos,int prefix_bits) dict {
   if pos<0||pos>=input.len||prefix_bits<1||prefix_bits>8 { return {"ok":false,"error":NET_EPROTO} }
   def mask=(1<<prefix_bits)-1
   def first=load8(input,pos)&255
   mut value=first&mask
   mut p=pos+1
   if value==mask {
      mut shift=0
      mut done=false
      while p<input.len&&!done {
         def b=load8(input,p)&255
         p+=1
         if shift>56 { return {"ok":false,"error":NET_EOVERFLOW} }
         value+=((b&127)<<shift)
         done=(b&128)==0
         shift+=7
      }
      if !done { return {"ok":false,"error":NET_EAGAIN,"needed":p+1} }
   }
   {"ok":true,"value":value,"next":p,"first":first}
}

fn _h3_read_qpack_string(str input,int pos,int prefix_bits,bool huffman_flag) dict {
   def length=_h3_read_prefixed_int(input,pos,prefix_bits)
   if !length.get("ok",false) { return length }
   def first=int(length.get("first",0))
   def is_huffman=huffman_flag&&(first&(1<<prefix_bits))!=0
   def start=int(length.get("next",0))
   def size=int(length.get("value",0))
   if size>65535||start+size>input.len { return {"ok":false,"error":NET_EPROTO} }
   def raw=_h3_sub(input,start,start+size)
   if is_huffman {
      mut bytes=[]
      mut i=0
      while i<raw.len { bytes=bytes.append(load8(raw,i)&255) i+=1 }
      def decoded=qpack_huffman_decode(bytes,65535)
      if !decoded.get("ok",false) { return decoded }
      return {"ok":true,"value":decoded.get("value",""),"next":start+size}
   }
   {"ok":true,"value":raw,"next":start+size}
}

fn _h3_qpack_static(int index) dict {
   qpack_static_entry(index)
}

;; RFC 9114 §4.3: pseudo-headers precede regular fields, appear at most once and
;; never in trailers; a repeated content-length is a framing ambiguity.
fn _h3_header_add(dict headers, str name, str value, bool regular_seen) dict {
   "Validate and merge one decoded field; returns its RFC 7541 entry size."
   if name.len == 0 || !_h3_header_name_safe(name) { return {"ok": false} }
   mut k = 0
   while k < value.len {
      def c = load8(value, k) & 255
      if (c < 32 && c != 9) || c == 127 { return {"ok": false} }
      k += 1
   }
   if load8(name, 0) == 58 {
      if regular_seen || headers.has(name) { return {"ok": false} }
   } else {
      if name == "content-length" && headers.has(name) { return {"ok": false} }
      regular_seen = true
   }
   headers[name] = headers.has(name) ? to_str(headers[name]) + ", " + value : value
   {"ok": true, "regular": regular_seen, "size": name.len + value.len + 32}
}

fn h3_qpack_decode_headers(str block,int max_list=H3_MAX_FIELD_SECTION) dict {
   "Decode the static and literal QPACK field forms supported by the zero-dynamic-table encoder. Huffman and dynamic references fail closed."
   if block.len<2||load8(block,0)!=0||load8(block,1)!=0 { return {"ok":false,"error":NET_EUNSUP} }
   if max_list<0||max_list>1048576 { return {"ok":false,"error":NET_EINVAL} }
   mut headers={}
   mut regular_seen=false
   mut total=0
   mut p=2
   mut count=0
   while p<block.len {
      def first=load8(block,p)&255
      if (first&128)!=0 {
         def idx=_h3_read_prefixed_int(block,p,6)
         if !idx.get("ok",false)||(first&64)==0 { return {"ok":false,"error":NET_EUNSUP} }
         def field=_h3_qpack_static(int(idx.get("value",-1)))
         if field.len==0 { return {"ok":false,"error":NET_EUNSUP} }
         def name=to_str(field["name"])
         def value=to_str(field["value"])
         def added=_h3_header_add(headers,name,value,regular_seen)
         if !added.get("ok",false) { return {"ok":false,"error":NET_EPROTO} }
         total+=int(added.get("size",0))
         if total>max_list { return {"ok":false,"error":NET_EOVERFLOW} }
         regular_seen=bool(added.get("regular",false))
         p=int(idx.get("next",0))
      } elif (first&224)==32 {
         def name_field=_h3_read_prefixed_int(block,p,3)
         if !name_field.get("ok",false) { return {"ok":false,"error":NET_EPROTO} }
         def name_start=int(name_field.get("next",0))
         def name_size=int(name_field.get("value",0))
         if name_size<1||name_size>65535||name_start+name_size>block.len { return {"ok":false,"error":NET_EPROTO} }
         def encoded_name=_h3_sub(block,name_start,name_start+name_size)
         mut name=encoded_name
         if (first&8)!=0 {
            mut name_bytes=[]
            mut j=0
            while j<encoded_name.len { name_bytes=name_bytes.append(load8(encoded_name,j)&255) j+=1 }
            def decoded_name=qpack_huffman_decode(name_bytes,65535)
            if !decoded_name.get("ok",false) { return decoded_name }
            name=to_str(decoded_name.get("value",""))
         }
         if !_h3_header_name_safe(name) { return {"ok":false,"error":NET_EPROTO} }
         def value_field=_h3_read_qpack_string(block,name_start+name_size,7,true)
         if !value_field.get("ok",false) { return value_field }
         def value=to_str(value_field.get("value",""))
         def added=_h3_header_add(headers,name,value,regular_seen)
         if !added.get("ok",false) { return {"ok":false,"error":NET_EPROTO} }
         total+=int(added.get("size",0))
         if total>max_list { return {"ok":false,"error":NET_EOVERFLOW} }
         regular_seen=bool(added.get("regular",false))
         p=int(value_field.get("next",0))
      } elif (first&192)==64 {
         def name_idx=_h3_read_prefixed_int(block,p,4)
         if !name_idx.get("ok",false)||(first&16)==0 { return {"ok":false,"error":NET_EUNSUP} }
         def field=_h3_qpack_static(int(name_idx.get("value",-1)))
         if field.len==0 { return {"ok":false,"error":NET_EUNSUP} }
         def value_field=_h3_read_qpack_string(block,int(name_idx.get("next",0)),7,true)
         if !value_field.get("ok",false) { return value_field }
         def name=to_str(field["name"])
         def value=to_str(value_field.get("value",""))
         def added=_h3_header_add(headers,name,value,regular_seen)
         if !added.get("ok",false) { return {"ok":false,"error":NET_EPROTO} }
         total+=int(added.get("size",0))
         if total>max_list { return {"ok":false,"error":NET_EOVERFLOW} }
         regular_seen=bool(added.get("regular",false))
         p=int(value_field.get("next",0))
      } else { return {"ok":false,"error":NET_EUNSUP} }
      count+=1
      if count>256 { return {"ok":false,"error":NET_EOVERFLOW} }
   }
   {"ok":true,"error":NET_OK,"headers":headers,"count":count}
}

fn h3_settings_encode(int qpack_capacity=0,int max_field_section=65536,int blocked_streams=0) str {
   if qpack_capacity<0||qpack_capacity>1073741823||max_field_section<0||max_field_section>1073741823||blocked_streams<0||blocked_streams>1073741823 { return "" }
   mut payload=""
   payload=_h3_join(payload,quic_varint_encode(1))
   payload=_h3_join(payload,quic_varint_encode(qpack_capacity))
   payload=_h3_join(payload,quic_varint_encode(6))
   payload=_h3_join(payload,quic_varint_encode(max_field_section))
   payload=_h3_join(payload,quic_varint_encode(7))
   payload=_h3_join(payload,quic_varint_encode(blocked_streams))
   h3_encode_frame(4,payload)
}

fn h3_settings_parse(str payload) dict {
   mut p=0
   mut settings={}
   mut count=0
   while p<payload.len {
      def key=quic_varint_decode(payload,p)
      if !key.get("ok",false) { return {"ok":false,"error":NET_EPROTO} }
      def id=int(key.get("value",0))
      ;; RFC 9114 sections 7.2.4.1 and 11.2.2 reserve the superseded HTTP/2 settings.
      if id>=2 && id<=5 { return {"ok":false,"error":NET_EPROTO} }
      p=int(key.get("next",0))
      def value=quic_varint_decode(payload,p)
      if !value.get("ok",false) { return {"ok":false,"error":NET_EPROTO} }
      p=int(value.get("next",0))
      def k=to_str(id)
      if settings.has(k) { return {"ok":false,"error":NET_EPROTO} }
      settings=settings.set(k,value.get("value",0))
      count+=1
      if count>64 { return {"ok":false,"error":NET_EOVERFLOW} }
   }
   {"ok":true,"error":NET_OK,"settings":settings,"count":count}
}

fn h3_encode_request(str method,str authority,str path,str body="",list headers=[]) str {
   def qpack=h3_qpack_encode_headers(method,"https",authority,path,headers)
   if qpack.len==0||body.len>H3_MAX_FRAME { return "" }
   mut out=h3_encode_frame(1,qpack)
   if body.len>0 { out=_h3_join(out,h3_encode_frame(0,body)) }
   out
}

fn h3_response_new(int max_body=67108864) dict {
   {"buffer":"","headers":dict(),"trailers":dict(),"body":"","body_chunks":[],"body_len":0,
      "max_body":max_body,"complete":false,"headers_seen":false}
}

;; DATA payloads are retained as coalesced chunks and joined once at FIN, so a
;; peer sending many small DATA frames cannot force quadratic reassembly. A
;; chunk is merged while it is below 4 KiB, which also bounds the chunk count.
fn _h3_body_push(dict state,str payload) bool {
   def used=int(state.get("body_len",0))
   if used<0||used+payload.len>int(state.get("max_body",0)) { return false }
   mut chunks=state.get("body_chunks",[])
   if chunks.len>0&&to_str(chunks[chunks.len-1]).len<4096 {
      chunks[chunks.len-1]=to_str(chunks[chunks.len-1])+payload
   } else { chunks=chunks.append(payload) }
   state["body_chunks"]=chunks
   state["body_len"]=used+payload.len
   true
}

fn _h3_body_finish(dict state) {
   mut raw=[]
   def chunks=state.get("body_chunks",[])
   mut i=0
   while i<chunks.len {
      def chunk=to_str(chunks[i])
      mut j=0
      while j<chunk.len { raw=raw.append(load8(chunk,j)&255) j+=1 }
      i+=1
   }
   state["body"]=bytes_to_str(raw)
}

fn h3_response_feed(dict state,str data,bool fin=false) dict {
   if int(state.get("max_body",0))<0||
   int(state.get("body_len",0))+to_str(state.get("buffer","")).len+data.len>int(state.get("max_body",0))+H3_MAX_FIELD_SECTION {
      return {"ok":false,"error":NET_EOVERFLOW,"state":state}
   }
   mut buffer=_h3_join(to_str(state.get("buffer","")),data)
   mut p=0
   mut frames=0
   while p<buffer.len {
      def frame=h3_parse_frame(buffer,p)
      if !frame.get("ok",false) {
         if int(frame.get("error",0))==NET_EAGAIN { break }
         return {"ok":false,"error":int(frame.get("error",NET_EPROTO)),"state":state}
      }
      def typ=int(frame.get("type",-1))
      def payload=to_str(frame.get("payload",""))
      if typ==1 {
         def decoded=h3_qpack_decode_headers(payload)
         if !decoded.get("ok",false) { return {"ok":false,"error":int(decoded.get("error",NET_EPROTO)),"state":state} }
         if !state.get("headers_seen",false) {
            state["headers"]=decoded.get("headers",dict())
            state["headers_seen"]=true
         } else { state["trailers"]=decoded.get("headers",dict()) }
      } elif typ==0 {
         if !state.get("headers_seen",false) { return {"ok":false,"error":NET_EPROTO,"state":state} }
         if !_h3_body_push(state,payload) { return {"ok":false,"error":NET_EOVERFLOW,"state":state} }
      } elif typ==4 { return {"ok":false,"error":NET_EPROTO,"state":state} }
      p=int(frame.get("consumed",0))
      frames+=1
      if frames>1024 { return {"ok":false,"error":NET_EOVERFLOW,"state":state} }
   }
   state["buffer"]=_h3_sub(buffer,p,buffer.len)
   if fin {
      if to_str(state.get("buffer","")).len!=0||!state.get("headers_seen",false) { return {"ok":false,"error":NET_EPROTO,"state":state} }
      _h3_body_finish(state)
      state["complete"]=true
   }
   {"ok":true,"state":state,"complete":state.get("complete",false),"body_len":int(state.get("body_len",0))}
}

fn h3_qpack_encoder_stream(list instructions,bool include_stream_type=true) list<int> {
   "Wrap QPACK encoder instructions for an HTTP/3 unidirectional stream(type 0x02)."
   if instructions.len>1048576 { return [] }
   mut out=[]
   if include_stream_type { out=[2] }
   mut i=0
   while i<instructions.len { out=out.append(int(instructions[i])&255) i+=1 }
   out
}

fn h3_qpack_decoder_stream(list instructions,bool include_stream_type=true) list<int> {
   "Wrap QPACK decoder instructions for an HTTP/3 unidirectional stream(type 0x03)."
   if instructions.len>1048576 { return [] }
   mut out=[]
   if include_stream_type { out=[3] }
   mut i=0
   while i<instructions.len { out=out.append(int(instructions[i])&255) i+=1 }
   out
}

fn h3_encode_request_qpack(dict qpack_state,int stream_id,str method,str authority,
   str path,str body="",list headers=[],bool include_encoder_stream_type=true) dict {
   "Encode HTTP/3 request frames through the stateful QPACK encoder."
   if method.len==0||authority.len==0||path.len==0||body.len>H3_MAX_FRAME||headers.len>128||stream_id<0 { return {"ok":false,"error":NET_EINVAL,"state":qpack_state} }
   mut fields=[{"name":":method","value":method},{"name":":scheme","value":"https"},
      {"name":":authority","value":authority},{"name":":path","value":path}]
   mut i=0
   while i<headers.len {
      def row=headers[i]
      if !is_dict(row) { return {"ok":false,"error":NET_EINVAL,"state":qpack_state} }
      def name=lower(to_str(row.get("name","")))
      def value=to_str(row.get("value",""))
      if !_h3_header_name_safe(name)||value.len>65535 { return {"ok":false,"error":NET_EINVAL,"state":qpack_state} }
      mut j=0
      while j<value.len { def c=load8(value,j) if c<32&&c!=9||c==127 { return {"ok":false,"error":NET_EINVAL,"state":qpack_state} } j+=1 }
      fields=fields.append({"name":name,"value":value,"never_index":row.get("never_index",false)})
      i+=1
   }
   def encoded=qpack_encode_field_section(qpack_state,stream_id,fields)
   if !encoded.get("ok",false) { return encoded }
   def block=bytes_to_str(encoded.get("block",[]))
   mut request=h3_encode_frame(1,block)
   if request.len==0 { return {"ok":false,"error":NET_EPROTO,"state":qpack_state} }
   if body.len>0 { request=_h3_join(request,h3_encode_frame(0,body)) }
   def drained=qpack_drain_encoder_stream(encoded.get("state",dict()))
   def encoder_stream=h3_qpack_encoder_stream(drained.get("data",[]),include_encoder_stream_type)
   {"ok":true,"error":NET_OK,"request":request,"encoder_stream":bytes_to_str(encoder_stream),
      "encoder_stream_id":6,"state":drained.get("state",dict()),
      "required_insert_count":encoded.get("required_insert_count",0)}
}

fn _h3_str_bytes(str input) list<int> {
   mut out=[]
   mut i=0
   while i<input.len { out=out.append(load8(input,i)&255) i+=1 }
   out
}

fn h3_response_feed_qpack(dict state,str data,bool fin,dict qpack_state,int stream_id) dict {
   "Feed an HTTP/3 response while decoding field sections against a stateful QPACK table."
   if int(state.get("max_body",0))<0||
   int(state.get("body_len",0))+to_str(state.get("buffer","")).len+data.len>int(state.get("max_body",0))+H3_MAX_FIELD_SECTION {
      return {"ok":false,"error":NET_EOVERFLOW,"state":state,"qpack_state":qpack_state}
   }
   mut buffer=_h3_join(to_str(state.get("buffer","")),data)
   mut p=0
   mut frames=0
   mut qstate=qpack_state
   while p<buffer.len {
      def frame=h3_parse_frame(buffer,p)
      if !frame.get("ok",false) {
         if int(frame.get("error",0))==NET_EAGAIN { break }
         return {"ok":false,"error":int(frame.get("error",NET_EPROTO)),"state":state,"qpack_state":qstate}
      }
      def typ=int(frame.get("type",-1))
      def payload=to_str(frame.get("payload",""))
      if typ==1 {
         def decoded=qpack_decode_field_section(qstate,stream_id,_h3_str_bytes(payload))
         if !decoded.get("ok",false) { return {"ok":false,"error":int(decoded.get("error",NET_EPROTO)),"blocked":decoded.get("blocked",false),"state":state,"qpack_state":qstate} }
         qstate=decoded.get("state",qstate)
         mut headers=dict()
         ;; Trailers may not carry pseudo-headers, so a pseudo in a second block
         ;; fails the same duplicate/ordering rule seen by the static decoder.
         mut regular_seen=bool(state.get("headers_seen",false))
         def fields=decoded.get("fields",[])
         mut total=0
         mut i=0
         while i<fields.len {
            def added=_h3_header_add(headers,to_str(fields[i].get("name","")),to_str(fields[i].get("value","")),regular_seen)
            if !added.get("ok",false) { return {"ok":false,"error":NET_EPROTO,"state":state,"qpack_state":qstate} }
            total+=int(added.get("size",0))
            if total>H3_MAX_FIELD_SECTION { return {"ok":false,"error":NET_EOVERFLOW,"state":state,"qpack_state":qstate} }
            regular_seen=bool(added.get("regular",false))
            i+=1
         }
         if !state.get("headers_seen",false) { state["headers"]=headers state["headers_seen"]=true }
         else { state["trailers"]=headers }
      } elif typ==0 {
         if !state.get("headers_seen",false) { return {"ok":false,"error":NET_EPROTO,"state":state,"qpack_state":qstate} }
         if !_h3_body_push(state,payload) { return {"ok":false,"error":NET_EOVERFLOW,"state":state,"qpack_state":qstate} }
      } elif typ==4 {
         ;; SETTINGS belongs on the control stream, never a request stream.
         return {"ok":false,"error":NET_EPROTO,"state":state,"qpack_state":qstate}
      }
      p=int(frame.get("consumed",0))
      frames+=1
      if frames>1024 { return {"ok":false,"error":NET_EOVERFLOW,"state":state,"qpack_state":qstate} }
   }
   state["buffer"]=_h3_sub(buffer,p,buffer.len)
   if fin {
      if to_str(state.get("buffer","")).len!=0||!state.get("headers_seen",false) { return {"ok":false,"error":NET_EPROTO,"state":state,"qpack_state":qstate} }
      _h3_body_finish(state)
      state["complete"]=true
   }
   def feedback=qpack_drain_decoder_stream(qstate)
   qstate=feedback.get("state",qstate)
   def decoder_stream=h3_qpack_decoder_stream(feedback.get("data",[]),true)
   {"ok":true,"state":state,"qpack_state":qstate,"complete":state.get("complete",false),
      "body_len":int(state.get("body_len",0)),
      "decoder_stream":bytes_to_str(decoder_stream),"decoder_stream_id":10}
}

#main {
   def settings=h3_settings_encode(0,65536,0)
   def frame=h3_parse_frame(settings)
   def parsed=h3_settings_parse(to_str(frame.get("payload","")))
   assert(frame.get("ok",false)&&int(frame.get("type",0))==4,"HTTP/3 SETTINGS frame")
   assert(parsed.get("ok",false)&&int(parsed.get("settings",{}).get("6",0))==65536,"HTTP/3 settings values")
   def request=h3_encode_request("GET","example.com","/","",[{"name":"accept","value":"*/*"}])
   def headers=h3_parse_frame(request)
   assert(headers.get("ok",false)&&int(headers.get("type",0))==1,"HTTP/3 HEADERS request frame")
   assert(h3_encode_request("GET","example.com","/","",[{"name":"x-test","value":"bad\r\nvalue"}]).len==0,"reject invalid request header value")
   print("✓ core.os.net.h3 framing checks passed")
}
