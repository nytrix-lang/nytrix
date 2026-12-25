;; Keywords: net qpack rfc9204 http3 huffman headers
;; RFC 9204 QPACK primitives: static table, HPACK Huffman string coding,
;; prefixed integers, and bounded dynamic-table state.
;; Callers must preserve encoder/decoder stream ordering and respect blocked-stream
;; and table-capacity limits; field sections are parsed with explicit byte bounds.
;; References:
;; - core.os.net
;; - RFC 9204
module core.os.net.qpack(qpack_static_entry, qpack_huffman_encode,
   qpack_huffman_decode, qpack_string_encode, qpack_string_decode,
   qpack_state_new, qpack_set_capacity, qpack_insert_literal,
   qpack_encode_field_section, qpack_decode_field_section,
   qpack_apply_encoder_stream, qpack_apply_decoder_stream,
   qpack_drain_encoder_stream, qpack_drain_decoder_stream)
use core
use core.math.bin (bytes_to_str)
use core.os.net.err (NET_OK, NET_EINVAL, NET_EPROTO, NET_EOVERFLOW, NET_EAGAIN, NET_EUNSUP)

;; Generated from RFC 9204 Appendix A and RFC 7541 Appendix B.
def QPACK_STATIC_NAMES=[":authority", ":path", "age", "content-disposition", "content-length", "cookie", "date", "etag", "if-modified-since", "if-none-match", "last-modified", "link", "location", "referer", "set-cookie", ":method", ":method", ":method", ":method", ":method", ":method", ":method", ":scheme", ":scheme", ":status", ":status", ":status", ":status", ":status", "accept", "accept", "accept-encoding", "accept-ranges", "access-control-allow-headers", "access-control-allow-headers", "access-control-allow-origin", "cache-control", "cache-control", "cache-control", "cache-control", "cache-control", "cache-control", "content-encoding", "content-encoding", "content-type", "content-type", "content-type", "content-type", "content-type", "content-type", "content-type", "content-type", "content-type", "content-type", "content-type", "range", "strict-transport-security", "strict-transport-security", "strict-transport-security", "vary", "vary", "x-content-type-options", "x-xss-protection", ":status", ":status", ":status", ":status", ":status", ":status", ":status", ":status", ":status", "accept-language", "access-control-allow-credentials", "access-control-allow-credentials", "access-control-allow-headers", "access-control-allow-methods", "access-control-allow-methods", "access-control-allow-methods", "access-control-expose-headers", "access-control-request-headers", "access-control-request-method", "access-control-request-method", "alt-svc", "authorization", "content-security-policy", "early-data", "expect-ct", "forwarded", "if-range", "origin", "purpose", "server", "timing-allow-origin", "upgrade-insecure-requests", "user-agent", "x-forwarded-for", "x-frame-options", "x-frame-options"]
def QPACK_STATIC_VALUES=["", "/", "0", "", "0", "", "", "", "", "", "", "", "", "", "", "CONNECT", "DELETE", "GET", "HEAD", "OPTIONS", "POST", "PUT", "http", "https", "103", "200", "304", "404", "503", "*/*", "application/dns-message", "gzip, deflate, br", "bytes", "cache-control", "content-type", "*", "max-age=0", "max-age=2592000", "max-age=604800", "no-cache", "no-store", "public, max-age=31536000", "br", "gzip", "application/dns-message", "application/javascript", "application/json", "application/x-www-form-urlencoded", "image/gif", "image/jpeg", "image/png", "text/css", "text/html; charset=utf-8", "text/plain", "text/plain;charset=utf-8", "bytes=0-", "max-age=31536000", "max-age=31536000; includesubdomains", "max-age=31536000; includesubdomains; preload", "accept-encoding", "origin", "nosniff", "1; mode=block", "100", "204", "206", "302", "400", "403", "421", "425", "500", "", "FALSE", "TRUE", "*", "get", "get, post, options", "options", "content-length", "content-type", "get", "post", "clear", "", "script-src 'none'; object-src 'none'; base-uri 'none'", "1", "", "", "", "", "prefetch", "", "*", "1", "", "", "deny", "sameorigin"]

fn _qp_huffman_codes() list<int> {
   [0x1ff8, 0x7fffd8, 0xfffffe2, 0xfffffe3, 0xfffffe4, 0xfffffe5, 0xfffffe6, 0xfffffe7, 0xfffffe8, 0xffffea, 0x3ffffffc, 0xfffffe9, 0xfffffea, 0x3ffffffd, 0xfffffeb, 0xfffffec, 0xfffffed, 0xfffffee, 0xfffffef, 0xffffff0, 0xffffff1, 0xffffff2, 0x3ffffffe, 0xffffff3, 0xffffff4, 0xffffff5, 0xffffff6, 0xffffff7, 0xffffff8, 0xffffff9, 0xffffffa, 0xffffffb, 0x14, 0x3f8, 0x3f9, 0xffa, 0x1ff9, 0x15, 0xf8, 0x7fa, 0x3fa, 0x3fb, 0xf9, 0x7fb, 0xfa, 0x16, 0x17, 0x18, 0x0, 0x1, 0x2, 0x19, 0x1a, 0x1b, 0x1c, 0x1d, 0x1e, 0x1f, 0x5c, 0xfb, 0x7ffc, 0x20, 0xffb, 0x3fc, 0x1ffa, 0x21, 0x5d, 0x5e, 0x5f, 0x60, 0x61, 0x62, 0x63, 0x64, 0x65, 0x66, 0x67, 0x68, 0x69, 0x6a, 0x6b, 0x6c, 0x6d, 0x6e, 0x6f, 0x70, 0x71, 0x72, 0xfc, 0x73, 0xfd, 0x1ffb, 0x7fff0, 0x1ffc, 0x3ffc, 0x22, 0x7ffd, 0x3, 0x23, 0x4, 0x24, 0x5, 0x25, 0x26, 0x27, 0x6, 0x74, 0x75, 0x28, 0x29, 0x2a, 0x7, 0x2b, 0x76, 0x2c, 0x8, 0x9, 0x2d, 0x77, 0x78, 0x79, 0x7a, 0x7b, 0x7ffe, 0x7fc, 0x3ffd, 0x1ffd, 0xffffffc, 0xfffe6, 0x3fffd2, 0xfffe7, 0xfffe8, 0x3fffd3, 0x3fffd4, 0x3fffd5, 0x7fffd9, 0x3fffd6, 0x7fffda, 0x7fffdb, 0x7fffdc, 0x7fffdd, 0x7fffde, 0xffffeb, 0x7fffdf, 0xffffec, 0xffffed, 0x3fffd7, 0x7fffe0, 0xffffee, 0x7fffe1, 0x7fffe2, 0x7fffe3, 0x7fffe4, 0x1fffdc, 0x3fffd8, 0x7fffe5, 0x3fffd9, 0x7fffe6, 0x7fffe7, 0xffffef, 0x3fffda, 0x1fffdd, 0xfffe9, 0x3fffdb, 0x3fffdc, 0x7fffe8, 0x7fffe9, 0x1fffde, 0x7fffea, 0x3fffdd, 0x3fffde, 0xfffff0, 0x1fffdf, 0x3fffdf, 0x7fffeb, 0x7fffec, 0x1fffe0, 0x1fffe1, 0x3fffe0, 0x1fffe2, 0x7fffed, 0x3fffe1, 0x7fffee, 0x7fffef, 0xfffea, 0x3fffe2, 0x3fffe3, 0x3fffe4, 0x7ffff0, 0x3fffe5, 0x3fffe6, 0x7ffff1, 0x3ffffe0, 0x3ffffe1, 0xfffeb, 0x7fff1, 0x3fffe7, 0x7ffff2, 0x3fffe8, 0x1ffffec, 0x3ffffe2, 0x3ffffe3, 0x3ffffe4, 0x7ffffde, 0x7ffffdf, 0x3ffffe5, 0xfffff1, 0x1ffffed, 0x7fff2, 0x1fffe3, 0x3ffffe6, 0x7ffffe0, 0x7ffffe1, 0x3ffffe7, 0x7ffffe2, 0xfffff2, 0x1fffe4, 0x1fffe5, 0x3ffffe8, 0x3ffffe9, 0xffffffd, 0x7ffffe3, 0x7ffffe4, 0x7ffffe5, 0xfffec, 0xfffff3, 0xfffed, 0x1fffe6, 0x3fffe9, 0x1fffe7, 0x1fffe8, 0x7ffff3, 0x3fffea, 0x3fffeb, 0x1ffffee, 0x1ffffef, 0xfffff4, 0xfffff5, 0x3ffffea, 0x7ffff4, 0x3ffffeb, 0x7ffffe6, 0x3ffffec, 0x3ffffed, 0x7ffffe7, 0x7ffffe8, 0x7ffffe9, 0x7ffffea, 0x7ffffeb, 0xffffffe, 0x7ffffec, 0x7ffffed, 0x7ffffee, 0x7ffffef, 0x7fffff0, 0x3ffffee, 0x3fffffff]
}

fn _qp_huffman_lengths() list<int> {
   [13, 23, 28, 28, 28, 28, 28, 28, 28, 24, 30, 28, 28, 30, 28, 28, 28, 28, 28, 28, 28, 28, 30, 28, 28, 28, 28, 28, 28, 28, 28, 28, 6, 10, 10, 12, 13, 6, 8, 11, 10, 10, 8, 11, 8, 6, 6, 6, 5, 5, 5, 6, 6, 6, 6, 6, 6, 6, 7, 8, 15, 6, 12, 10, 13, 6, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 8, 7, 8, 13, 19, 13, 14, 6, 15, 5, 6, 5, 6, 5, 6, 6, 6, 5, 7, 7, 6, 6, 6, 5, 6, 7, 6, 5, 5, 6, 7, 7, 7, 7, 7, 15, 11, 14, 13, 28, 20, 22, 20, 20, 22, 22, 22, 23, 22, 23, 23, 23, 23, 23, 24, 23, 24, 24, 22, 23, 24, 23, 23, 23, 23, 21, 22, 23, 22, 23, 23, 24, 22, 21, 20, 22, 22, 23, 23, 21, 23, 22, 22, 24, 21, 22, 23, 23, 21, 21, 22, 21, 23, 22, 23, 23, 20, 22, 22, 22, 23, 22, 22, 23, 26, 26, 20, 19, 22, 23, 22, 25, 26, 26, 26, 27, 27, 26, 24, 25, 19, 21, 26, 27, 27, 26, 27, 24, 21, 21, 26, 26, 28, 27, 27, 27, 20, 24, 20, 21, 22, 21, 21, 23, 22, 22, 25, 25, 24, 24, 26, 23, 26, 27, 26, 26, 27, 27, 27, 27, 27, 28, 27, 27, 27, 27, 27, 26, 30]
}

fn qpack_static_entry(int index) dict {
   if index<0||index>=99 { return dict() }
   {"name":QPACK_STATIC_NAMES[index],"value":QPACK_STATIC_VALUES[index]}
}

fn _qp_int_encode(int value,int prefix_bits,int high_bits=0) list<int> {
   if value<0||prefix_bits<1||prefix_bits>8||high_bits<0||high_bits>255 { return [] }
   def max=(1<<prefix_bits)-1
   if value<max { return [high_bits|value] }
   mut out=[high_bits|max]
   mut remaining=value-max
   while remaining>=128 { out=out.append((remaining&127)|128) remaining=remaining/128 }
   out.append(remaining&127)
}

fn _qp_int_decode(list data,int pos,int prefix_bits) dict {
   if pos<0||pos>=data.len||prefix_bits<1||prefix_bits>8 { return {"ok":false,"error":NET_EPROTO} }
   def max=(1<<prefix_bits)-1
   mut value=int(data[pos])&max
   mut p=pos+1
   if value==max {
      mut shift=0
      mut done=false
      while p<data.len&&!done {
         def b=int(data[p])&255
         p+=1
         if shift>56||value+((b&127)<<shift)>4611686018427387903 { return {"ok":false,"error":NET_EOVERFLOW} }
         value+=(b&127)<<shift
         done=(b&128)==0
         shift+=7
      }
      if !done { return {"ok":false,"error":NET_EAGAIN} }
   }
   {"ok":true,"value":value,"next":p,"first":int(data[pos])&255}
}

fn qpack_huffman_encode(str input) list<int> {
   def codes=_qp_huffman_codes()
   def lengths=_qp_huffman_lengths()
   if codes.len!=257||lengths.len!=257 { return [] }
   mut out=[]
   mut current=0
   mut used=0
   mut i=0
   while i<input.len {
      def symbol=load8(input,i)&255
      def code=int(codes[symbol])
      def bits=int(lengths[symbol])
      mut bit=bits-1
      while bit>=0 {
         current=(current<<1)|((code>>bit)&1)
         used+=1
         if used==8 { out=out.append(current) current=0 used=0 }
         bit-=1
      }
      i+=1
   }
   if used>0 { current=(current<<(8-used))|((1<<(8-used))-1) out=out.append(current) }
   out
}

fn qpack_huffman_decode(list input,int max_output=65536) dict {
   "Decode the RFC 7541 Huffman code; reject EOS, bad padding, and encoded input above 1 MiB."
   def codes=_qp_huffman_codes()
   def lengths=_qp_huffman_lengths()
   if input.len>1048576 { return {"ok":false,"error":NET_EOVERFLOW} }
   if codes.len!=257||lengths.len!=257||max_output<0||max_output>1048576 { return {"ok":false,"error":NET_EINVAL} }
   ;; Index codes by their length-prefixed integer so each input bit performs
   ;; one bounded lookup instead of rescanning all 257 symbols.
   mut decode_table={}
   mut symbol_index=0
   while symbol_index<257 {
      def code_len=int(lengths[symbol_index])
      decode_table[(1<<code_len)|int(codes[symbol_index])]=symbol_index
      symbol_index+=1
   }
   mut out=[]
   mut code=0
   mut bits=0
   mut tail=0
   mut i=0
   while i<input.len {
      def byte=int(input[i])&255
      mut bit=7
      while bit>=0 {
         code=(code<<1)|((byte>>bit)&1)
         bits+=1
         tail=((tail<<1)|((byte>>bit)&1))&255
         def symbol=int(decode_table.get((1<<bits)|code,-1))
         if symbol>=0 {
            if symbol==256||out.len>=max_output { return {"ok":false,"error":NET_EPROTO} }
            out=out.append(symbol)
            code=0
            bits=0
            tail=0
         } elif bits>=30 { return {"ok":false,"error":NET_EPROTO} }
         bit-=1
      }
      i+=1
   }
   if bits>7||tail!=((1<<bits)-1) { return {"ok":false,"error":NET_EPROTO} }
   {"ok":true,"error":NET_OK,"bytes":out,"value":bytes_to_str(out)}
}

fn qpack_string_encode(str value,bool use_huffman=true) list<int> {
   def encoded=use_huffman?qpack_huffman_encode(value):[]
   if use_huffman&&encoded.len>0&&encoded.len<value.len {
      mut out=_qp_int_encode(encoded.len,7,128)
      mut i=0
      while i<encoded.len { out=out.append(int(encoded[i])&255) i+=1 }
      return out
   }
   mut out=_qp_int_encode(value.len,7,0)
   mut i=0
   while i<value.len { out=out.append(load8(value,i)&255) i+=1 }
   out
}

fn qpack_string_decode(list input,int pos=0,int max_output=65536) dict {
   def length=_qp_int_decode(input,pos,7)
   if !length.get("ok",false) { return length }
   def first=int(length.get("first",0))
   def size=int(length.get("value",0))
   def start=int(length.get("next",0))
   if size<0||size>max_output||start+size>input.len { return {"ok":false,"error":NET_EPROTO} }
   mut bytes=[]
   mut i=start
   while i<start+size { bytes=bytes.append(int(input[i])&255) i+=1 }
   if (first&128)!=0 {
      def decoded=qpack_huffman_decode(bytes,max_output)
      if !decoded.get("ok",false) { return decoded }
      return {"ok":true,"value":decoded["value"],"bytes":decoded["bytes"],"next":start+size}
   }
   {"ok":true,"value":bytes_to_str(bytes),"bytes":bytes,"next":start+size}
}

fn qpack_state_new(int max_capacity=0) dict {
   if max_capacity<0||max_capacity>1048576 { max_capacity=0 }
   {"max_capacity":max_capacity,"capacity":0,"size":0,"insert_count":0,
      "known_received":0,"entries":[],"encoder_out":[],"decoder_out":[],
      "sections":dict(),"blocked_streams":0,"error":NET_OK}
}

fn qpack_set_capacity(dict state,int capacity) dict {
   if capacity<0||capacity>int(state.get("max_capacity",0)) { return {"ok":false,"error":NET_EPROTO,"state":state} }
   mut entries=state.get("entries",[])
   mut size=int(state.get("size",0))
   while size>capacity {
      if entries.len==0 { return {"ok":false,"error":NET_EPROTO,"state":state} }
      def last=entries[entries.len-1]
      if int(last.get("refs",0))>0||int(last.get("absolute",0))>=int(state.get("known_received",0)) { return {"ok":false,"error":NET_EAGAIN,"state":state} }
      size-=int(last.get("size",0))
      entries=entries.pop()
   }
   state["entries"]=entries
   state["size"]=size
   state["capacity"]=capacity
   def instruction=_qp_int_encode(capacity,5,32)
   state["encoder_out"]=_qp_join(state.get("encoder_out",[]),instruction)
   {"ok":true,"state":state,"instruction":instruction}
}

fn _qp_join(list a,list b) list<int> {
   mut out=a
   mut i=0
   while i<b.len { out=out.append(int(b[i])&255) i+=1 }
   out
}

fn qpack_insert_literal(dict state,str name,str value) dict {
   def entry_size=name.len+value.len+32
   def capacity=int(state.get("capacity",0))
   if name.len==0||name.len>65535||value.len>65535||entry_size>capacity { return {"ok":false,"error":NET_EINVAL,"state":state} }
   mut entries=state.get("entries",[])
   mut size=int(state.get("size",0))
   while size+entry_size>capacity {
      if entries.len==0 { return {"ok":false,"error":NET_EPROTO,"state":state} }
      def last=entries[entries.len-1]
      if int(last.get("refs",0))>0||int(last.get("absolute",0))>=int(state.get("known_received",0)) { return {"ok":false,"error":NET_EAGAIN,"state":state} }
      size-=int(last.get("size",0))
      entries=entries.pop()
   }
   mut instruction=_qp_int_encode(name.len,5,64)
   mut i=0
   while i<name.len { instruction=instruction.append(load8(name,i)&255) i+=1 }
   instruction=_qp_join(instruction,qpack_string_encode(value,true))
   def absolute=int(state.get("insert_count",0))
   entries=[{"name":name,"value":value,"size":entry_size,"absolute":absolute,"refs":0}]+entries
   state["entries"]=entries
   state["size"]=size+entry_size
   state["insert_count"]=absolute+1
   state["encoder_out"]=_qp_join(state.get("encoder_out",[]),instruction)
   {"ok":true,"state":state,"absolute":absolute,"instruction":instruction}
}

fn _qp_decoder_add(dict state,str name,str value) dict {
   def entry_size=name.len+value.len+32
   if name.len==0||entry_size>int(state.get("capacity",0)) { return {"ok":false,"error":NET_EPROTO,"state":state} }
   mut entries=state.get("entries",[])
   mut size=int(state.get("size",0))
   while size+entry_size>int(state.get("capacity",0))&&entries.len>0 {
      def old=entries[entries.len-1]
      size-=int(old.get("size",0))
      entries=entries.pop()
   }
   if size+entry_size>int(state.get("capacity",0)) { return {"ok":false,"error":NET_EPROTO,"state":state} }
   def absolute=int(state.get("insert_count",0))
   entries=[{"name":name,"value":value,"size":entry_size,"absolute":absolute,"refs":0}]+entries
   state["entries"]=entries
   state["size"]=size+entry_size
   state["insert_count"]=absolute+1
   {"ok":true,"state":state}
}

fn _qp_decoder_name(dict state,bool static_table,int index) dict {
   if index<0 { return dict() }
   if static_table { return qpack_static_entry(index) }
   def entries=state.get("entries",[])
   if index>=entries.len { return dict() }
   entries[index]
}

fn qpack_apply_encoder_stream(dict state,list instructions) dict {
   "Apply bounded QPACK encoder instructions to the decoder-side dynamic table."
   if instructions.len>1048576 { return {"ok":false,"error":NET_EOVERFLOW,"state":state} }
   mut p=0
   def before_count=int(state.get("insert_count",0))
   while p<instructions.len {
      def first=int(instructions[p])&255
      if (first&224)==32 {
         def cap=_qp_int_decode(instructions,p,5)
         if !cap.get("ok",false)||int(cap.get("value",0))>int(state.get("max_capacity",0)) { return {"ok":false,"error":NET_EPROTO,"state":state} }
         state["capacity"]=cap["value"]
         p=int(cap["next"])
         mut entries=state.get("entries",[])
         mut size=int(state.get("size",0))
         while size>int(state["capacity"])&&entries.len>0 { def old=entries[entries.len-1] size-=int(old.get("size",0)) entries=entries.pop() }
         if size>int(state["capacity"]) { return {"ok":false,"error":NET_EPROTO,"state":state} }
         state["entries"]=entries
         state["size"]=size
      } elif (first&128)!=0 {
         def name_ref=_qp_int_decode(instructions,p,6)
         if !name_ref.get("ok",false) { return name_ref }
         def name_entry=_qp_decoder_name(state,(first&64)!=0,int(name_ref.get("value",-1)))
         if name_entry.len==0 { return {"ok":false,"error":NET_EPROTO,"state":state} }
         def value=qpack_string_decode(instructions,int(name_ref.get("next",0)),65535)
         if !value.get("ok",false) { return {"ok":false,"error":NET_EPROTO,"state":state} }
         def added=_qp_decoder_add(state,to_str(name_entry.get("name","")),to_str(value.get("value","")))
         if !added.get("ok",false) { return added }
         state=added["state"]
         p=int(value.get("next",0))
      } elif (first&224)==0 {
         def duplicate=_qp_int_decode(instructions,p,5)
         if !duplicate.get("ok",false) { return duplicate }
         def source=_qp_decoder_name(state,false,int(duplicate.get("value",-1)))
         if source.len==0 { return {"ok":false,"error":NET_EPROTO,"state":state} }
         def added=_qp_decoder_add(state,to_str(source.get("name","")),to_str(source.get("value","")))
         if !added.get("ok",false) { return added }
         state=added["state"]
         p=int(duplicate.get("next",0))
      } elif (first&192)==64 {
         def name_len=_qp_int_decode(instructions,p,5)
         if !name_len.get("ok",false) { return name_len }
         def name_size=int(name_len.get("value",0))
         def name_start=int(name_len.get("next",0))
         if name_size<1||name_size>65535||name_start+name_size>instructions.len { return {"ok":false,"error":NET_EPROTO,"state":state} }
         mut name_bytes=[]
         mut j=name_start
         while j<name_start+name_size { name_bytes=name_bytes.append(int(instructions[j])&255) j+=1 }
         def name=(first&32)!=0?qpack_huffman_decode(name_bytes,65535):{"ok":true,"value":bytes_to_str(name_bytes)}
         if !name.get("ok",false) { return {"ok":false,"error":NET_EPROTO,"state":state} }
         def val=qpack_string_decode(instructions,name_start+name_size,65535)
         if !val.get("ok",false) { return {"ok":false,"error":NET_EPROTO,"state":state} }
         def added=_qp_decoder_add(state,to_str(name.get("value","")),to_str(val.get("value","")))
         if !added.get("ok",false) { return added }
         state=added["state"]
         p=int(val["next"])
      } else {
         return {"ok":false,"error":NET_EUNSUP,"state":state}
      }
   }
   def inserted=int(state.get("insert_count",0))-before_count
   if inserted>0 { state["decoder_out"]=_qp_join(state.get("decoder_out",[]),_qp_int_encode(inserted,6,0)) }
   {"ok":true,"error":NET_OK,"state":state}
}

fn qpack_apply_decoder_stream(dict state,list instructions) dict {
   if instructions.len>1048576 { return {"ok":false,"error":NET_EOVERFLOW,"state":state} }
   mut p=0
   while p<instructions.len {
      def first=int(instructions[p])&255
      if (first&128)!=0 {
         def ack=_qp_int_decode(instructions,p,7)
         if !ack.get("ok",false) { return ack }
         def id=to_str(ack.get("value",0))
         if !state.get("sections",dict()).has(id) { return {"ok":false,"error":NET_EPROTO,"state":state} }
         def refs=state.get("sections",dict()).get(id,[])
         mut entries=state.get("entries",[])
         mut i=0
         while i<entries.len { if refs.contains(entries[i].get("absolute",-1)) { entries[i]["refs"]=int(entries[i].get("refs",0))-1 } i+=1 }
         state["entries"]=entries
         state["sections"]=state.get("sections",dict()).remove(id)
         p=int(ack["next"])
      } elif (first&192)==64 {
         def cancel=_qp_int_decode(instructions,p,6)
         if !cancel.get("ok",false) { return cancel }
         def id=to_str(cancel.get("value",0))
         if !state.get("sections",dict()).has(id) { return {"ok":false,"error":NET_EPROTO,"state":state} }
         def refs=state.get("sections",dict()).get(id,[])
         mut entries=state.get("entries",[])
         mut i=0
         while i<entries.len { if refs.contains(entries[i].get("absolute",-1)) { entries[i]["refs"]=int(entries[i].get("refs",0))-1 } i+=1 }
         state["entries"]=entries
         state["sections"]=state.get("sections",dict()).remove(id)
         p=int(cancel["next"])
      } else {
         def increment=_qp_int_decode(instructions,p,6)
         if !increment.get("ok",false)||int(increment.get("value",0))==0 { return {"ok":false,"error":NET_EPROTO,"state":state} }
         state["known_received"]=int(state.get("known_received",0))+int(increment["value"])
         if int(state["known_received"])>int(state.get("insert_count",0)) { return {"ok":false,"error":NET_EPROTO,"state":state} }
         p=int(increment["next"])
      }
   }
   {"ok":true,"state":state}
}

fn _qp_static_exact(str name,str value) int {
   mut i=0
   while i<99 {
      def entry=qpack_static_entry(i)
      if to_str(entry.get("name",""))==name&&to_str(entry.get("value",""))==value { return i }
      i+=1
   }
   -1
}

fn _qp_static_name(str name) int {
   mut i=0
   while i<99 {
      if to_str(qpack_static_entry(i).get("name",""))==name { return i }
      i+=1
   }
   -1
}

fn _qp_dynamic_exact(dict state,str name,str value) int {
   def entries=state.get("entries",[])
   mut i=0
   while i<entries.len {
      def entry=entries[i]
      if to_str(entry.get("name",""))==name&&to_str(entry.get("value",""))==value&&
      int(entry.get("absolute",-1))<int(state.get("known_received",0)) { return int(entry.get("absolute",-1)) }
      i+=1
   }
   -1
}

fn _qp_dynamic_name(dict state,str name) int {
   def entries=state.get("entries",[])
   mut i=0
   while i<entries.len {
      def entry=entries[i]
      if to_str(entry.get("name",""))==name&&int(entry.get("absolute",-1))<int(state.get("known_received",0)) { return int(entry.get("absolute",-1)) }
      i+=1
   }
   -1
}

fn _qp_ref_add(list<int> refs,int absolute) list<int> {
   if !refs.contains(absolute) { refs=refs.append(absolute) }
   refs
}

fn _qp_literal_field(list out,str name,str value,bool never_index=false) list<int> {
   def encoded_name=qpack_huffman_encode(name)
   def huffman_name=encoded_name.len>0&&encoded_name.len<name.len
   def name_data=huffman_name?encoded_name:_qp_string_bytes(name)
   def flags=32|(never_index?16:0)|(huffman_name?8:0)
   mut result=_qp_join(out,_qp_int_encode(name_data.len,3,flags))
   result=_qp_join(result,name_data)
   _qp_join(result,qpack_string_encode(value,true))
}

fn _qp_string_bytes(str value) list<int> {
   mut out=[]
   mut i=0
   while i<value.len { out=out.append(load8(value,i)&255) i+=1 }
   out
}

fn qpack_encode_field_section(dict state,int stream_id,list fields) dict {
   if stream_id<0||stream_id>4611686018427387903||fields.len>256 { return {"ok":false,"error":NET_EINVAL,"state":state} }
   mut encoded_fields=[]
   mut refs=[]
   mut required=0
   def base=int(state.get("insert_count",0))
   mut i=0
   while i<fields.len {
      def field=fields[i]
      if !is_dict(field) { return {"ok":false,"error":NET_EINVAL,"state":state} }
      def name=to_str(field.get("name",""))
      def value=to_str(field.get("value",""))
      if name.len==0||name.len>65535||value.len>65535||!is_str(field.get("name",""))||!is_str(field.get("value","")) { return {"ok":false,"error":NET_EINVAL,"state":state} }
      def never=field.get("never_index",false)
      def static_index=_qp_static_exact(name,value)
      def dynamic_absolute=never?-1:_qp_dynamic_exact(state,name,value)
      if static_index>=0&&!never {
         encoded_fields=_qp_join(encoded_fields,_qp_int_encode(static_index,6,192))
      } elif dynamic_absolute>=0 {
         def relative=base-dynamic_absolute-1
         if relative<0||dynamic_absolute>=int(state.get("known_received",0)) { return {"ok":false,"error":NET_EPROTO,"state":state} }
         encoded_fields=_qp_join(encoded_fields,_qp_int_encode(relative,6,128))
         refs=_qp_ref_add(refs,dynamic_absolute)
         if dynamic_absolute+1>required { required=dynamic_absolute+1 }
      } else {
         def static_name=_qp_static_name(name)
         def dynamic_name=never?-1:_qp_dynamic_name(state,name)
         if static_name>=0 {
            encoded_fields=_qp_join(encoded_fields,_qp_int_encode(static_name,4,80|(never?32:0)))
            encoded_fields=_qp_join(encoded_fields,qpack_string_encode(value,true))
         } elif dynamic_name>=0 {
            def relative=base-dynamic_name-1
            if relative<0||dynamic_name>=int(state.get("known_received",0)) { return {"ok":false,"error":NET_EPROTO,"state":state} }
            encoded_fields=_qp_join(encoded_fields,_qp_int_encode(relative,4,64|(never?32:0)))
            encoded_fields=_qp_join(encoded_fields,qpack_string_encode(value,true))
            refs=_qp_ref_add(refs,dynamic_name)
            if dynamic_name+1>required { required=dynamic_name+1 }
         } else { encoded_fields=_qp_literal_field(encoded_fields,name,value,never) }
      }
      i+=1
   }
   mut prefix=[]
   if required==0 { prefix=[0,0] }
   else {
      def max_entries=int(state.get("max_capacity",0))/32
      if max_entries==0 { return {"ok":false,"error":NET_EPROTO,"state":state} }
      def encoded_required=(required%(2*max_entries))+1
      prefix=_qp_int_encode(encoded_required,8,0)
      if base>=required { prefix=_qp_join(prefix,_qp_int_encode(base-required,7,0)) }
      else { prefix=_qp_join(prefix,_qp_int_encode(required-base-1,7,128)) }
   }
   def block=_qp_join(prefix,encoded_fields)
   if refs.len>0 {
      mut entries=state.get("entries",[])
      mut j=0
      while j<refs.len {
         mut k=0
         while k<entries.len { if int(entries[k].get("absolute",-1))==int(refs[j]) { entries[k]["refs"]=int(entries[k].get("refs",0))+1 } k+=1 }
         j+=1
      }
      state["entries"]=entries
      mut sections=state.get("sections",dict())
      sections[to_str(stream_id)]={"refs":refs,"required":required}
      state["sections"]=sections
   }
   {"ok":true,"error":NET_OK,"block":block,"state":state,"required_insert_count":required,"base":base}
}

fn _qp_decode_ric(dict state,int encoded) dict {
   if encoded==0 { return {"ok":true,"required":0} }
   def max_entries=int(state.get("max_capacity",0))/32
   def full_range=2*max_entries
   if max_entries==0||encoded>full_range { return {"ok":false,"error":NET_EPROTO} }
   def total=int(state.get("insert_count",0))
   def max_value=total+max_entries
   def max_wrapped=(max_value/full_range)*full_range
   mut required=max_wrapped+encoded-1
   if required>max_value {
      if required<=full_range { return {"ok":false,"error":NET_EPROTO} }
      required-=full_range
   }
   if required<=0 { return {"ok":false,"error":NET_EPROTO} }
   {"ok":true,"required":required}
}

fn _qp_absolute_entry(dict state,int absolute,int required) dict {
   if absolute<0||absolute>=required { return dict() }
   def entries=state.get("entries",[])
   mut i=0
   while i<entries.len { if int(entries[i].get("absolute",-1))==absolute { return entries[i] } i+=1 }
   dict()
}

fn qpack_decode_field_section(dict state,int stream_id,list block,int max_fields=256,int max_list=65536) dict {
   if stream_id<0||block.len<2||block.len>1048576||max_fields<1||max_fields>4096||max_list<0||max_list>1048576 {
      return {"ok":false,"error":NET_EPROTO,"state":state}
   }
   def ric=_qp_int_decode(block,0,8)
   if !ric.get("ok",false) { return {"ok":false,"error":NET_EPROTO,"state":state} }
   def required_result=_qp_decode_ric(state,int(ric.get("value",0)))
   if !required_result.get("ok",false) { return {"ok":false,"error":NET_EPROTO,"state":state} }
   def required=int(required_result.get("required",0))
   if required>int(state.get("insert_count",0)) { return {"ok":false,"error":NET_EAGAIN,"blocked":true,"required_insert_count":required,"state":state} }
   def delta=_qp_int_decode(block,int(ric.get("next",0)),7)
   if !delta.get("ok",false) { return {"ok":false,"error":NET_EPROTO,"state":state} }
   def delta_value=int(delta.get("value",0))
   mut base=0
   if (int(delta.get("first",0))&128)!=0 {
      if required<=delta_value { return {"ok":false,"error":NET_EPROTO,"state":state} }
      base=required-delta_value-1
   } else { base=required+delta_value }
   if base<0||base>int(state.get("insert_count",0))+int(state.get("max_capacity",0))/32 { return {"ok":false,"error":NET_EPROTO,"state":state} }
   mut p=int(delta.get("next",0))
   mut list<dict> fields=[]
   mut refs=[]
   mut total=0
   while p<block.len {
      def first=int(block[p])&255
      mut name=""
      mut value=""
      mut never_index=false
      if (first&128)!=0 {
         def idx=_qp_int_decode(block,p,6)
         if !idx.get("ok",false) { return {"ok":false,"error":NET_EPROTO,"state":state} }
         if (first&64)!=0 {
            def entry=qpack_static_entry(int(idx.get("value",-1)))
            if entry.len==0 { return {"ok":false,"error":NET_EPROTO,"state":state} }
            name=to_str(entry.get("name","")) value=to_str(entry.get("value",""))
         } else {
            def absolute=base-int(idx.get("value",0))-1
            def entry=_qp_absolute_entry(state,absolute,required)
            if entry.len==0 { return {"ok":false,"error":NET_EPROTO,"state":state} }
            name=to_str(entry.get("name","")) value=to_str(entry.get("value","")) refs=_qp_ref_add(refs,absolute)
         }
         p=int(idx.get("next",0))
      } elif (first&240)==16 {
         def idx=_qp_int_decode(block,p,4)
         if !idx.get("ok",false) { return {"ok":false,"error":NET_EPROTO,"state":state} }
         def absolute=base+int(idx.get("value",0))
         def entry=_qp_absolute_entry(state,absolute,required)
         if entry.len==0 { return {"ok":false,"error":NET_EPROTO,"state":state} }
         name=to_str(entry.get("name","")) value=to_str(entry.get("value","")) refs=_qp_ref_add(refs,absolute)
         p=int(idx.get("next",0))
      } elif (first&192)==64 {
         def idx=_qp_int_decode(block,p,4)
         if !idx.get("ok",false) { return {"ok":false,"error":NET_EPROTO,"state":state} }
         never_index=(first&32)!=0
         if (first&16)!=0 {
            def entry=qpack_static_entry(int(idx.get("value",-1)))
            if entry.len==0 { return {"ok":false,"error":NET_EPROTO,"state":state} }
            name=to_str(entry.get("name",""))
         } else {
            def absolute=base-int(idx.get("value",0))-1
            def entry=_qp_absolute_entry(state,absolute,required)
            if entry.len==0 { return {"ok":false,"error":NET_EPROTO,"state":state} }
            name=to_str(entry.get("name","")) refs=_qp_ref_add(refs,absolute)
         }
         def val=qpack_string_decode(block,int(idx.get("next",0)),65535)
         if !val.get("ok",false) { return {"ok":false,"error":NET_EPROTO,"state":state} }
         value=to_str(val.get("value","")) p=int(val.get("next",0))
      } elif (first&240)==0 {
         def idx=_qp_int_decode(block,p,3)
         if !idx.get("ok",false) { return {"ok":false,"error":NET_EPROTO,"state":state} }
         never_index=(first&8)!=0
         def absolute=base+int(idx.get("value",0))
         def entry=_qp_absolute_entry(state,absolute,required)
         if entry.len==0 { return {"ok":false,"error":NET_EPROTO,"state":state} }
         name=to_str(entry.get("name","")) refs=_qp_ref_add(refs,absolute)
         def val=qpack_string_decode(block,int(idx.get("next",0)),65535)
         if !val.get("ok",false) { return {"ok":false,"error":NET_EPROTO,"state":state} }
         value=to_str(val.get("value","")) p=int(val.get("next",0))
      } elif (first&224)==32 {
         def nlen=_qp_int_decode(block,p,3)
         if !nlen.get("ok",false) { return {"ok":false,"error":NET_EPROTO,"state":state} }
         never_index=(first&16)!=0
         def size=int(nlen.get("value",0))
         def start=int(nlen.get("next",0))
         if size<1||size>65535||start+size>block.len { return {"ok":false,"error":NET_EPROTO,"state":state} }
         mut name_bytes=[]
         mut i=start
         while i<start+size { name_bytes=name_bytes.append(int(block[i])&255) i+=1 }
         if (first&8)!=0 {
            def decoded=qpack_huffman_decode(name_bytes,65535)
            if !decoded.get("ok",false) { return {"ok":false,"error":NET_EPROTO,"state":state} }
            name=to_str(decoded.get("value",""))
         } else { name=bytes_to_str(name_bytes) }
         def val=qpack_string_decode(block,start+size,65535)
         if !val.get("ok",false) { return {"ok":false,"error":NET_EPROTO,"state":state} }
         value=to_str(val.get("value","")) p=int(val.get("next",0))
      } else { return {"ok":false,"error":NET_EPROTO,"state":state} }
      if name.len==0||fields.len>=max_fields { return {"ok":false,"error":NET_EOVERFLOW,"state":state} }
      total+=name.len+value.len+32
      if total>max_list { return {"ok":false,"error":NET_EOVERFLOW,"state":state} }
      fields=fields.append({"name":name,"value":value,"never_index":never_index})
   }
   if refs.len>0 {
      mut entries=state.get("entries",[])
      mut j=0
      while j<refs.len { mut k=0 while k<entries.len { if int(entries[k].get("absolute",-1))==int(refs[j]) { entries[k]["refs"]=int(entries[k].get("refs",0))+1 } k+=1 } j+=1 }
      state["entries"]=entries
      mut sections=state.get("sections",dict())
      sections[to_str(stream_id)]={"refs":refs,"required":required}
      state["sections"]=sections
      state["decoder_out"]=_qp_join(state.get("decoder_out",[]),_qp_int_encode(stream_id,7,128))
   }
   {"ok":true,"error":NET_OK,"fields":fields,"state":state,"required_insert_count":required,"base":base}
}

fn qpack_drain_encoder_stream(dict state) dict {
   def data=state.get("encoder_out",[])
   state["encoder_out"]=[]
   {"data":data,"state":state}
}

fn qpack_drain_decoder_stream(dict state) dict {
   def data=state.get("decoder_out",[])
   state["decoder_out"]=[]
   {"data":data,"state":state}
}
