;; Keywords: net websocket rfc6455 framing upgrade
;; WebSocket HTTP/1.1 upgrade and strict frame codec.
;; References:
;; - core.os.net
;; - RFC 6455
module core.os.net.ws(ws_accept_value, ws_new_key, ws_upgrade_request, ws_verify_upgrade,
   ws_parse_frame, ws_encode_frame, ws_new_decoder, ws_accept_frame, ws_client_connect,
   ws_write_message, ws_read_frame, ws_ping, ws_pong, ws_close)
use core
use core.str (_substr)
use core.str (find, lower, split)
use core.math.bin (bytes_to_base64, bytes_to_str, _xor32, str_to_bytes, zero_list)
use core.os.net.tls13 (tls13_random_bytes, tls13_client_handshake,
   tls13_write_application, tls13_read_application, tls13_close)
use core.os.net.h1 (h1_parse_response_head)
use core.os.net.socket (socket_connect, socket_set_timeout_ms, write_socket_all, read_socket, close_socket)
use core.os.net.err (NET_OK, NET_EINVAL, NET_EPROTO, NET_EIO, NET_EOVERFLOW)

def WS_GUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
def WS_MAX_FRAME = 16777216

fn _ws_octet(int n) str { bytes_to_str([n & 255]) }

fn _ws_rol(int x, int n) int { ((x << n) | (x >> (32 - n))) & 0xffffffff }

fn _ws_sha1(str message) list<int> {
   mut data = []
   mut i = 0
   while i < message.len { data = data.append(load8(message, i) & 255) i += 1 }
   def bit_len = message.len * 8
   data = data.append(128)
   while data.len % 64 != 56 { data = data.append(0) }
   data = data.append((bit_len >> 56) & 255).append((bit_len >> 48) & 255)
   data = data.append((bit_len >> 40) & 255).append((bit_len >> 32) & 255)
   data = data.append((bit_len >> 24) & 255).append((bit_len >> 16) & 255)
   data = data.append((bit_len >> 8) & 255).append(bit_len & 255)
   mut h0 = 0x67452301
   mut h1 = 0xefcdab89
   mut h2 = 0x98badcfe
   mut h3 = 0x10325476
   mut h4 = 0xc3d2e1f0
   mut off = 0
   while off < data.len {
      mut w = []
      i = 0
      while i < 16 {
         def p = off + i * 4
         w = w.append(((int(data[p]) & 255) << 24) | ((int(data[p + 1]) & 255) << 16) |
            ((int(data[p + 2]) & 255) << 8) | (int(data[p + 3]) & 255))
         i += 1
      }
      while i < 80 {
         w = w.append(_ws_rol(int(w[i - 3]) ^ int(w[i - 8]) ^ int(w[i - 14]) ^ int(w[i - 16]), 1))
         i += 1
      }
      mut a = h0
      mut b = h1
      mut c = h2
      mut d = h3
      mut e = h4
      i = 0
      while i < 80 {
         mut f = 0
         mut k = 0
         if i < 20 { f = (b & c) | ((~b) & d) k = 0x5a827999 }
         elif i < 40 { f = b ^ c ^ d k = 0x6ed9eba1 }
         elif i < 60 { f = (b & c) | (b & d) | (c & d) k = 0x8f1bbcdc }
         else { f = b ^ c ^ d k = 0xca62c1d6 }
         def temp = (_ws_rol(a, 5) + f + e + k + int(w[i])) & 0xffffffff
         e = d
         d = c
         c = _ws_rol(b, 30)
         b = a
         a = temp
         i += 1
      }
      h0 = (h0 + a) & 0xffffffff
      h1 = (h1 + b) & 0xffffffff
      h2 = (h2 + c) & 0xffffffff
      h3 = (h3 + d) & 0xffffffff
      h4 = (h4 + e) & 0xffffffff
      off += 64
   }
   [ (h0 >> 24) & 255, (h0 >> 16) & 255, (h0 >> 8) & 255, h0 & 255,
      (h1 >> 24) & 255, (h1 >> 16) & 255, (h1 >> 8) & 255, h1 & 255,
      (h2 >> 24) & 255, (h2 >> 16) & 255, (h2 >> 8) & 255, h2 & 255,
      (h3 >> 24) & 255, (h3 >> 16) & 255, (h3 >> 8) & 255, h3 & 255,
      (h4 >> 24) & 255, (h4 >> 16) & 255, (h4 >> 8) & 255, h4 & 255 ]
}

fn ws_accept_value(str key) str { bytes_to_base64(_ws_sha1(key + WS_GUID)) }

fn ws_new_key() str {
   def raw = tls13_random_bytes(16)
   if raw.len != 16 { return "" }
   bytes_to_base64(raw)
}

fn ws_upgrade_request(str host, str path, str key) str {
   if host.len == 0 || path.len == 0 || key.len == 0 || find(host, "\r") >= 0 ||
   find(host, "\n") >= 0 || find(path, "\r") >= 0 || find(path, "\n") >= 0 { return "" }
   "GET " + path + " HTTP/1.1\r\nHost: " + host + "\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: " + key + "\r\nSec-WebSocket-Version: 13\r\n\r\n"
}

fn ws_verify_upgrade(str response, str key) dict {
   def parsed = h1_parse_response_head(response)
   if !parsed.get("ok", false) || int(parsed.get("status", 0)) != 101 { return {"ok": false, "error": NET_EPROTO} }
   def headers = parsed.get("headers", {})
   if lower(to_str(headers.get("upgrade", ""))) != "websocket" ||
   find(lower(to_str(headers.get("connection", ""))), "upgrade") < 0 ||
   to_str(headers.get("sec-websocket-accept", "")) != ws_accept_value(key) {
      return {"ok": false, "error": NET_EPROTO}
   }
   {"ok": true, "error": NET_OK, "headers": headers}
}

fn ws_parse_frame(str input, bool from_server=true, int max_frame=WS_MAX_FRAME) dict {
   "Parse a complete RFC 6455 frame; enforce masking role, lengths, RSV, and control-frame rules."
   if input.len < 2 { return {"ok": false, "error": NET_EPROTO, "needed": 2} }
   def a = load8(input, 0) & 255
   def b = load8(input, 1) & 255
   def fin = (a & 128) != 0
   def rsv = a & 112
   def opcode = a & 15
   def masked = (b & 128) != 0
   mut len = b & 127
   mut pos = 2
   if rsv != 0 || (opcode != 0 && opcode != 1 && opcode != 2 && opcode != 8 && opcode != 9 && opcode != 10) {
      return {"ok": false, "error": NET_EPROTO}
   }
   if from_server && masked { return {"ok": false, "error": NET_EPROTO} }
   if !from_server && !masked { return {"ok": false, "error": NET_EPROTO} }
   if len == 126 {
      if input.len < pos + 2 { return {"ok": false, "error": NET_EPROTO, "needed": pos + 2} }
      len = ((load8(input, pos) & 255) << 8) | (load8(input, pos + 1) & 255)
      if len < 126 { return {"ok": false, "error": NET_EPROTO} }
      pos += 2
   } elif len == 127 {
      if input.len < pos + 8 { return {"ok": false, "error": NET_EPROTO, "needed": pos + 8} }
      if load8(input, pos) != 0 { return {"ok": false, "error": NET_EOVERFLOW} }
      len = 0
      mut i = 0
      while i < 7 { len = len * 256 + (load8(input, pos + 1 + i) & 255) i += 1 }
      if len <= 65535 { return {"ok": false, "error": NET_EPROTO} }
      pos += 8
   }
   if len > max_frame || len < 0 { return {"ok": false, "error": NET_EOVERFLOW} }
   if opcode >= 8 && (!fin || len > 125) { return {"ok": false, "error": NET_EPROTO} }
   mut mask = []
   if masked {
      if input.len < pos + 4 { return {"ok": false, "error": NET_EPROTO, "needed": pos + 4} }
      mut i = 0
      while i < 4 { mask = mask.append(load8(input, pos + i) & 255) i += 1 }
      pos += 4
   }
   if input.len < pos + len { return {"ok": false, "error": NET_EPROTO, "needed": pos + len} }
   mut payload = ""
   mut i = 0
   while i < len {
      def c = load8(input, pos + i) & 255
      mut value = c
      if masked { value = _xor32(c, int(mask.get(i % 4, 0))) }
      payload = payload + _ws_octet(value)
      i += 1
   }
   {"ok": true, "error": NET_OK, "fin": fin, "opcode": opcode, "masked": masked,
      "payload": payload, "consumed": pos + len, "remainder": _substr(input, pos + len, input.len)}
}

fn ws_encode_frame(int opcode, str payload, bool mask=true, list mask_key=[]) str {
   "Encode a client frame. Mask keys come from OS CSPRNG unless explicitly supplied for deterministic tests."
   if opcode != 0 && opcode != 1 && opcode != 2 && opcode != 8 && opcode != 9 && opcode != 10 { return "" }
   if opcode >= 8 && payload.len > 125 { return "" }
   if payload.len > WS_MAX_FRAME { return "" }
   mut out = _ws_octet(128 | opcode)
   if payload.len < 126 { out = out + _ws_octet((mask ? 128 : 0) | payload.len) }
   elif payload.len <= 65535 {
      out = out + _ws_octet((mask ? 128 : 0) | 126) + _ws_octet((payload.len >> 8) & 255) + _ws_octet(payload.len & 255)
   } else {
      out = out + _ws_octet((mask ? 128 : 0) | 127) + _ws_octet(0) + _ws_octet(0) + _ws_octet(0) + _ws_octet(0)
      out = out + _ws_octet((payload.len >> 24) & 255) + _ws_octet((payload.len >> 16) & 255) + _ws_octet((payload.len >> 8) & 255) + _ws_octet(payload.len & 255)
   }
   mut key = mask_key
   if mask {
      if key.len == 0 { key = tls13_random_bytes(4) }
      if key.len != 4 { return "" }
      mut i = 0
      while i < 4 { out = out + _ws_octet(int(key.get(i, 0)) & 255) i += 1 }
   }
   mut i = 0
   while i < payload.len {
      def c = load8(payload, i) & 255
      mut value = c
      if mask { value = _xor32(c, int(key.get(i % 4, 0))) }
      out = out + _ws_octet(value)
      i += 1
   }
   out
}

fn ws_new_decoder(int max_message=WS_MAX_FRAME) dict {
   {"ok": true, "error": NET_OK, "fragment_opcode": 0, "fragment": "", "max_message": max_message}
}

fn ws_accept_frame(dict state, dict frame) dict {
   if !frame.get("ok", false) { return state.set("ok", false).set("error", NET_EPROTO) }
   def opcode = int(frame.get("opcode", -1))
   def fin = frame.get("fin", false)
   mut payload=""
   if is_str(frame.get("payload", "")) { payload=frame.get("payload", "") }
   if opcode >= 8 { return {"ok": true, "control": true, "opcode": opcode, "payload": payload, "state": state} }
   if opcode == 0 {
      if int(state.get("fragment_opcode", 0)) == 0 { return state.set("ok", false).set("error", NET_EPROTO) }
      def joined = to_str(state.get("fragment", "")) + payload
      if joined.len > int(state.get("max_message", WS_MAX_FRAME)) { return state.set("ok", false).set("error", NET_EOVERFLOW) }
      if fin { return {"ok": true, "control": false, "message": joined, "opcode": int(state.get("fragment_opcode", 0)), "state": ws_new_decoder(int(state.get("max_message", WS_MAX_FRAME)))} }
      return {"ok": true, "message": "", "state": state.set("fragment", joined)}
   }
   if opcode != 1 && opcode != 2 { return state.set("ok", false).set("error", NET_EPROTO) }
   if int(state.get("fragment_opcode", 0)) != 0 { return state.set("ok", false).set("error", NET_EPROTO) }
   if fin { return {"ok": true, "control": false, "message": payload, "opcode": opcode, "state": state} }
   {"ok": true, "message": "", "state": state.set("fragment_opcode", opcode).set("fragment", payload)}
}

fn _ws_write(dict session,str data) dict {
   def fd=int(session.get("fd",-1))
   if session.get("secure",false) {
      mut payload=str_to_bytes(data)
      def wr=tls13_write_application(fd,session.get("tls",{}),payload)
      _=zero_list(payload)
      if !wr.get("ok",false) { return {"ok":false,"error":NET_EIO,"session":session} }
      {"ok":true,"error":NET_OK,"session":session.set("tls",wr.get("session",{}))}
   } else {
      if write_socket_all(fd,data)!=data.len { return {"ok":false,"error":NET_EIO,"session":session} }
      {"ok":true,"error":NET_OK,"session":session}
   }
}

fn _ws_read_more(dict session) dict {
   def fd=int(session.get("fd",-1))
   if session.get("secure",false) {
      def rec=tls13_read_application(fd,session.get("tls",{}))
      if !rec.get("ok",false)||int(rec.get("type",0))!=23 { return {"ok":false,"error":NET_EIO,"session":session} }
      {"ok":true,"data":bytes_to_str(rec.get("content",[])),"session":session.set("tls",rec.get("session",{}))}
   } else {
      def data=read_socket(fd,4096)
      if data.len==0 { return {"ok":false,"error":NET_EIO,"session":session} }
      {"ok":true,"data":data,"session":session}
   }
}

fn ws_client_connect(str host, str path="/", int port=80, int timeout_ms=10000, bool secure=false) dict {
   "Perform and verify a WebSocket upgrade over TCP or TLS 1.3."
   def key = ws_new_key()
   def request = ws_upgrade_request(host, path, key)
   if key.len == 0 || request.len == 0 { return {"ok": false, "error": NET_EINVAL, "fd": -1} }
   def fd = socket_connect(host, port)
   if fd < 0 { return {"ok": false, "error": NET_EIO, "fd": -1} }
   _ = socket_set_timeout_ms(fd, timeout_ms)
   mut session={"fd":fd,"host":host,"secure":secure,"tls":{},"rxbuf":"","key":key,"closed":false}
   if secure {
      def hs=tls13_client_handshake(fd,host,[],"http/1.1",timeout_ms)
      if !hs.get("ok",false) { return {"ok":false,"error":hs.get("error",NET_EPROTO),"fd":-1} }
      session=session.set("tls",hs.get("session",{}))
   }
   def sent=_ws_write(session,request)
   if !sent.get("ok",false) { _=ws_close(session) return {"ok":false,"error":NET_EIO,"fd":-1} }
   session=sent.get("session",session)
   mut response=to_str(session.get("rxbuf",""))
   def header_end="\r\n\r\n"
   mut at=find(response,header_end)
   while at<0 && response.len<65536 {
      def next=_ws_read_more(session)
      if !next.get("ok",false) { _=ws_close(session) return {"ok":false,"error":NET_EIO,"fd":-1} }
      session=next.get("session",session)
      response=response+to_str(next.get("data",""))
      at=find(response,header_end)
   }
   if at<0 { _=ws_close(session) return {"ok":false,"error":NET_EOVERFLOW,"fd":-1} }
   def checked=ws_verify_upgrade(_substr(response,0,at+4),key)
   if !checked.get("ok",false) { _=ws_close(session) return {"ok":false,"error":NET_EPROTO,"fd":-1} }
   {"ok":true,"error":NET_OK,"fd":fd,"key":key,"secure":secure,"tls":session.get("tls",{}),
      "rxbuf":_substr(response,at+4,response.len),"closed":false}
}

fn ws_write_message(dict session,str payload,int opcode=1) dict {
   def frame=ws_encode_frame(opcode,payload,true)
   if frame.len==0 { return {"ok":false,"error":NET_EINVAL,"session":session} }
   _ws_write(session,frame)
}

fn ws_read_frame(dict session,int max_frame=WS_MAX_FRAME) dict {
   mut buffer=to_str(session.get("rxbuf",""))
   mut need=2
   while buffer.len<need {
      def more=_ws_read_more(session)
      if !more.get("ok",false) { return {"ok":false,"error":NET_EIO,"session":session} }
      session=more.get("session",session)
      buffer=buffer+to_str(more.get("data",""))
   }
   mut length=load8(buffer,1)&127
   mut pos=2
   if length==126 { need=4 }
   elif length==127 { need=10 }
   while buffer.len<need {
      def more=_ws_read_more(session)
      if !more.get("ok",false) { return {"ok":false,"error":NET_EIO,"session":session} }
      session=more.get("session",session)
      buffer=buffer+to_str(more.get("data",""))
   }
   if length==126 { length=((load8(buffer,2)&255)<<8)|(load8(buffer,3)&255) }
   elif length==127 {
      if load8(buffer,2)!=0 { return {"ok":false,"error":NET_EOVERFLOW,"session":session} }
      length=0
      mut i=3
      while i<10 { length=length*256+(load8(buffer,i)&255) i+=1 }
   }
   if length>max_frame { return {"ok":false,"error":NET_EOVERFLOW,"session":session} }
   pos=need
   need=pos+length
   while buffer.len<need {
      def more=_ws_read_more(session)
      if !more.get("ok",false) { return {"ok":false,"error":NET_EIO,"session":session} }
      session=more.get("session",session)
      buffer=buffer+to_str(more.get("data",""))
   }
   def parsed=ws_parse_frame(_substr(buffer,0,need),true,max_frame)
   if !parsed.get("ok",false) { _=ws_close(session) return {"ok":false,"error":parsed.get("error",NET_EPROTO),"session":session} }
   {"ok":true,"error":NET_OK,"frame":parsed,"session":session.set("rxbuf",_substr(buffer,need,buffer.len))}
}

fn ws_ping(dict session,str payload="") dict {
   if payload.len>125 { return {"ok":false,"error":NET_EINVAL,"session":session} }
   ws_write_message(session,payload,9)
}

fn ws_pong(dict session,str payload="") dict {
   if payload.len>125 { return {"ok":false,"error":NET_EINVAL,"session":session} }
   ws_write_message(session,payload,10)
}

fn ws_close(dict session) dict {
   def fd = int(session.get("fd", -1))
   if fd >= 0 {
      def frame=ws_encode_frame(8,"",true)
      _ = _ws_write(session,frame)
      if session.get("secure",false) { _=tls13_close(fd,session.get("tls",{})) }
      else { _ = close_socket(fd) }
   }
   session.set("fd", -1).set("tls",{}).set("key", "").set("rxbuf","").set("closed", true)
}

#main {
   assert(ws_accept_value("dGhlIHNhbXBsZSBub25jZQ==") == "s3pPLMBiTxaQ9kYGzzhZRbK+xOo=", "RFC 6455 accept vector")
   def frame = ws_encode_frame(1, "hello", true, [1, 2, 3, 4])
   def parsed = ws_parse_frame(frame, false)
   assert(parsed.get("ok", false) && parsed.get("payload", "") == "hello", "masked frame round trip")
   assert(!ws_parse_frame(_ws_octet(0x81) + _ws_octet(0x80), true).get("ok", false), "server masked-frame rejection")
   print("✓ core.os.net.ws self-test passed")
}
