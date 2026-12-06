;; Keywords: net mqtt mqtt311 iot publish subscribe qos
;; MQTT 3.1.1 packet framing and synchronous TCP client (QoS 0/1/2).
;; References:
;; - core.os.net
module core.os.net.mqtt(mqtt_parse_packet, mqtt_encode_remaining, mqtt_connect_packet,
   mqtt_publish_packet, mqtt_connect, mqtt_publish, mqtt_subscribe, mqtt_ping, mqtt_close)
use core
use core.str (find)
use core.math.bin (bytes_to_str, str_to_bytes, zero_list)
use core.os.net.tls13 (tls13_client_handshake, tls13_write_application, tls13_read_application, tls13_close)
use core.os.net.socket (socket_connect, socket_set_timeout_ms, write_socket_all, read_socket_exact, close_socket)
use core.os.net.err (NET_OK, NET_EINVAL, NET_EPROTO, NET_EIO, NET_EAGAIN, NET_EOVERFLOW)

def MQTT_MAX_PACKET = 1048576

fn _mqtt_octet(int v) str { bytes_to_str([v & 255]) }

fn _mqtt_u16(int v) str { _mqtt_octet((v >> 8) & 255) + _mqtt_octet(v & 255) }

fn _mqtt_read_u16(str s, int p) int { ((load8(s, p) & 255) << 8) | (load8(s, p + 1) & 255) }

fn mqtt_encode_remaining(int n) str {
   if n < 0 || n > 268435455 { return "" }
   mut out = ""
   mut v = n
   while true {
      mut digit = v % 128
      v = v / 128
      if v > 0 { digit = digit | 128 }
      out = out + _mqtt_octet(digit)
      if v == 0 { break }
   }
   out
}

fn _mqtt_flags_ok(int typ, int flags) bool {
   if typ == 3 { return ((flags >> 1) & 3) != 3 }
   if typ == 6 || typ == 8 || typ == 10 { return flags == 2 }
   flags == 0
}

fn mqtt_parse_packet(str input) dict {
   "Parse one complete MQTT 3.1.1 control packet from a stream prefix."
   if input.len < 2 { return {"ok": false, "error": NET_EPROTO, "needed": 2} }
   def first = load8(input, 0) & 255
   def typ = first >> 4
   def flags = first & 15
   if typ < 1 || typ > 14 || !_mqtt_flags_ok(typ, flags) { return {"ok": false, "error": NET_EPROTO, "type": typ} }
   mut rem = 0
   mut mul = 1
   mut pos = 1
   mut count = 0
   mut digit = 0
   while count < 4 {
      if pos >= input.len { return {"ok": false, "error": NET_EPROTO, "needed": pos + 1} }
      digit = load8(input, pos) & 255
      rem += (digit & 127) * mul
      pos += 1
      count += 1
      if (digit & 128) == 0 { break }
      mul *= 128
   }
   if (digit & 128) != 0 || (count > 1 && (digit & 127) == 0) { return {"ok": false, "error": NET_EPROTO, "type": typ} }
   if rem > MQTT_MAX_PACKET { return {"ok": false, "error": NET_EOVERFLOW, "type": typ} }
   if input.len < pos + rem { return {"ok": false, "error": NET_EAGAIN, "needed": pos + rem, "type": typ} }
   if (typ == 4 || typ == 5 || typ == 6 || typ == 7 || typ == 9 || typ == 11) && rem != 2 {
      return {"ok": false, "error": NET_EPROTO, "type": typ}
   }
   if (typ == 12 || typ == 13 || typ == 14) && rem != 0 { return {"ok": false, "error": NET_EPROTO, "type": typ} }
   {"ok": true, "error": NET_OK, "type": typ, "flags": flags, "remaining": rem,
      "header_len": pos, "consumed": pos + rem, "body": slice(input, pos, pos + rem, 1),
      "remainder": slice(input, pos + rem, input.len, 1)}
}

fn _mqtt_utf8(str s, int max=65535) bool {
   if s.len == 0 || s.len > max || s.len > 65535 { return false }
   mut i = 0
   while i < s.len { def c = load8(s, i) if c == 0 { return false } i += 1 }
   true
}

fn mqtt_connect_packet(str client_id, int keepalive=60, bool clean=true) str {
   "Build a basic MQTT 3.1.1 CONNECT packet without credentials or will data."
   if !_mqtt_utf8(client_id) || keepalive < 0 || keepalive > 65535 { return "" }
   def flags = clean ? 2 : 0
   def payload = _mqtt_u16(client_id.len) + client_id
   def variable = _mqtt_u16(4) + "MQTT" + chr(4) + chr(flags) + _mqtt_u16(keepalive)
   def rem = mqtt_encode_remaining(variable.len + payload.len)
   _mqtt_octet(16) + rem + variable + payload
}

fn mqtt_publish_packet(str topic, str payload, int qos=0, int packet_id=1, bool retain=false, bool dup=false) str {
   "Encode a PUBLISH packet with validated QoS and packet identifier."
   if !_mqtt_utf8(topic) || find(topic, "+") >= 0 || find(topic, "#") >= 0 || qos < 0 || qos > 2 ||
   (qos > 0 && (packet_id < 1 || packet_id > 65535)) { return "" }
   mut flags = (retain ? 1 : 0) | (qos << 1) | (dup ? 8 : 0)
   def body = _mqtt_u16(topic.len) + topic + (qos > 0 ? _mqtt_u16(packet_id) : "") + payload
   _mqtt_octet((3 << 4) | flags) + mqtt_encode_remaining(body.len) + body
}

fn _mqtt_read_exact(dict session,int want) dict {
   def fd=int(session.get("fd",-1))
   mut buffer=""
   if is_str(session.get("rxbuf","")) { buffer=session.get("rxbuf","") }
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
   {"ok":true,"data":slice(buffer,0,want,1),"session":session.set("rxbuf",slice(buffer,want,buffer.len,1))}
}

fn _mqtt_write(dict session,str packet) dict {
   def fd=int(session.get("fd",-1))
   if session.get("secure",false) {
      mut payload=str_to_bytes(packet)
      def wr=tls13_write_application(fd,session.get("tls",{}),payload)
      _=zero_list(payload)
      if !wr.get("ok",false) { return {"ok":false,"error":NET_EIO,"session":session} }
      {"ok":true,"error":NET_OK,"session":session.set("tls",wr.get("session",{}))}
   } else {
      if write_socket_all(fd,packet)!=packet.len { return {"ok":false,"error":NET_EIO,"session":session} }
      {"ok":true,"error":NET_OK,"session":session}
   }
}

fn _mqtt_read_packet(dict session, int max_packet=MQTT_MAX_PACKET) dict {
   def pre=_mqtt_read_exact(session,1)
   if !pre.get("ok",false) { return {"ok":false,"error":NET_EIO,"session":session} }
   session=pre.get("session",session)
   mut header=to_str(pre.get("data",""))
   mut remaining = 0
   mut multiplier = 1
   mut count = 0
   mut b = 0
   while count < 4 {
      def onerow=_mqtt_read_exact(session,1)
      if !onerow.get("ok",false) { return {"ok":false,"error":NET_EIO,"session":session} }
      session=onerow.get("session",session)
      def one=to_str(onerow.get("data",""))
      header = header + one
      b = load8(one, 0) & 255
      remaining += (b & 127) * multiplier
      multiplier *= 128
      count += 1
      if (b & 128) == 0 { break }
   }
   if (b & 128) != 0 || remaining > max_packet { return {"ok": false, "error": NET_EPROTO,"session":session} }
   def bodyrow=_mqtt_read_exact(session,remaining)
   if !bodyrow.get("ok",false) { return {"ok":false,"error":NET_EIO,"session":session} }
   session=bodyrow.get("session",session)
   mut body=""
   if is_str(bodyrow.get("data","")) { body=bodyrow.get("data","") }
   def parsed=mqtt_parse_packet(header+body)
   parsed.set("session",session)
}

fn mqtt_connect(str host, int port, str client_id, int keepalive=60, int timeout_ms=10000, bool secure=false) dict {
   "Connect to an MQTT 3.1.1 broker and validate a successful CONNACK."
   def packet = mqtt_connect_packet(client_id, keepalive, true)
   if packet.len == 0 { return {"ok": false, "error": NET_EINVAL, "fd": -1} }
   def fd = socket_connect(host, port)
   if fd < 0 { return {"ok": false, "error": NET_EIO, "fd": -1} }
   _ = socket_set_timeout_ms(fd, timeout_ms)
   mut session={"fd":fd,"secure":false,"tls":{},"rxbuf":"","closed":false,"packet_id":0,"keepalive":keepalive,"timeout_ms":timeout_ms,"pending_qos2":[]}
   if secure {
      def hs=tls13_client_handshake(fd,host,[],"none",timeout_ms)
      if !hs.get("ok",false) { return {"ok":false,"error":hs.get("error",NET_EPROTO),"fd":-1} }
      session=session.set("secure",true).set("tls",hs.get("session",{}))
   }
   def sent=_mqtt_write(session,packet)
   if !sent.get("ok",false) { _=mqtt_close(session) return {"ok":false,"error":NET_EIO,"fd":-1} }
   session=sent.get("session",session)
   def ack = _mqtt_read_packet(session, 16)
   if !ack.get("ok", false) || int(ack.get("type", 0)) != 2 || to_str(ack.get("body", "")).len != 2 ||
   load8(ack.get("body", ""), 0) != 0 || load8(ack.get("body", ""), 1) != 0 {
      _ = mqtt_close(session)
      return {"ok": false, "error": NET_EPROTO, "fd": -1, "connack": ack}
   }
   session=ack.get("session",session)
   session.set("ok",true).set("error",NET_OK)
}

fn _mqtt_next_id(dict session) dict {
   mut id = int(session.get("packet_id", 0)) + 1
   if id > 65535 { id = 1 }
   {"id": id, "session": session.set("packet_id", id)}
}

fn _mqtt_ack_id(dict packet) int {
   def body = to_str(packet.get("body", ""))
   if body.len < 2 { return -1 }
   _mqtt_read_u16(body, 0)
}

fn mqtt_publish(dict session, str topic, str payload, int qos=0, bool retain=false) dict {
   "Publish QoS 0/1/2; QoS 1 and 2 transactions are acknowledged synchronously."
   def idrow = qos > 0 ? _mqtt_next_id(session) : {"id": 0, "session": session}
   session = idrow.get("session", session)
   def packet = mqtt_publish_packet(topic, payload, qos, int(idrow.get("id", 0)), retain)
   def fd = int(session.get("fd", -1))
   if fd < 0 || packet.len == 0 { return {"ok": false, "error": NET_EINVAL, "session": session} }
   def sent=_mqtt_write(session,packet)
   if !sent.get("ok",false) { _ = mqtt_close(session) return {"ok": false, "error": NET_EIO, "session": session} }
   session=sent.get("session",session)
   if qos == 0 { return {"ok": true, "error": NET_OK, "session": session} }
   def ack = _mqtt_read_packet(session)
   if !ack.get("ok",false) { _=mqtt_close(session) return {"ok":false,"error":NET_EIO,"session":session} }
   session=ack.get("session",session)
   def expected = qos == 1 ? 4 : 5
   if !ack.get("ok", false) || int(ack.get("type", 0)) != expected || _mqtt_ack_id(ack) != int(idrow.get("id", 0)) {
      _ = mqtt_close(session)
      return {"ok": false, "error": NET_EPROTO, "session": session}
   }
   if qos == 2 {
      def rel = _mqtt_octet(0x62) + chr(2) + _mqtt_u16(int(idrow.get("id", 0)))
      def sentrel=_mqtt_write(session,rel)
      if !sentrel.get("ok",false) { _ = mqtt_close(session) return {"ok": false, "error": NET_EIO, "session": session} }
      session=sentrel.get("session",session)
      def comp = _mqtt_read_packet(session)
      if !comp.get("ok", false) || int(comp.get("type", 0)) != 7 || _mqtt_ack_id(comp) != int(idrow.get("id", 0)) {
         _ = mqtt_close(session)
         return {"ok": false, "error": NET_EPROTO, "session": session}
      }
      session=comp.get("session",session)
   }
   {"ok": true, "error": NET_OK, "session": session}
}

fn mqtt_subscribe(dict session, str topic, int qos=0) dict {
   if !_mqtt_utf8(topic) || qos < 0 || qos > 2 { return {"ok": false, "error": NET_EINVAL, "session": session} }
   def idrow = _mqtt_next_id(session)
   session = idrow.get("session", session)
   def id = int(idrow.get("id", 0))
   def body = _mqtt_u16(id) + _mqtt_u16(topic.len) + topic + chr(qos)
   def packet = _mqtt_octet(0x82) + mqtt_encode_remaining(body.len) + body
   def fd = int(session.get("fd", -1))
   if fd < 0 { return {"ok":false,"error":NET_EINVAL,"session":session} }
   def sent=_mqtt_write(session,packet)
   if !sent.get("ok",false) { _=mqtt_close(session) return {"ok":false,"error":NET_EIO,"session":session} }
   session=sent.get("session",session)
   def ack = _mqtt_read_packet(session)
   if !ack.get("ok", false) || int(ack.get("type", 0)) != 9 || _mqtt_ack_id(ack) != id { _=mqtt_close(session) return {"ok": false, "error": NET_EPROTO, "session": session} }
   session=ack.get("session",session)
   {"ok": true, "error": NET_OK, "session": session, "suback": ack}
}

fn mqtt_ping(dict session) dict {
   def fd = int(session.get("fd", -1))
   if fd < 0 { return {"ok":false,"error":NET_EINVAL,"session":session} }
   def sent=_mqtt_write(session,_mqtt_octet(0xC0)+chr(0))
   if !sent.get("ok",false) { _=mqtt_close(session) return {"ok":false,"error":NET_EIO,"session":session} }
   session=sent.get("session",session)
   def r = _mqtt_read_packet(session, 0)
   if !r.get("ok", false) || int(r.get("type", 0)) != 13 { _ = mqtt_close(session) return {"ok": false, "error": NET_EPROTO, "session": session} }
   session=r.get("session",session)
   {"ok": true, "error": NET_OK, "session": session}
}

fn mqtt_close(dict session) dict {
   def fd = int(session.get("fd", -1))
   if fd >= 0 && !session.get("closed", false) {
      _ = _mqtt_write(session, _mqtt_octet(0xE0) + chr(0))
      if session.get("secure",false) { _=tls13_close(fd,session.get("tls",{})) }
      else { _ = close_socket(fd) }
   }
   {"ok": true, "error": NET_OK, "session": session.set("fd", -1).set("tls",{}).set("rxbuf","").set("closed", true).set("pending_qos2", [])}
}

#main {
   def p = mqtt_parse_packet(_mqtt_octet(0xD0) + chr(0))
   assert(p.get("ok", false) && int(p.get("type", 0)) == 13, "MQTT PINGRESP parse")
   assert(!mqtt_parse_packet(_mqtt_octet(0xD0) + chr(1) + chr(0)).get("ok", false), "reject bad ping length")
   def conn = mqtt_connect_packet("nytrix-test", 30)
   assert(conn.len > 10 && load8(conn, 0) == 16, "MQTT CONNECT encode")
   def pub = mqtt_publish_packet("a/b", "payload", 1, 7)
   def parsed = mqtt_parse_packet(pub)
   assert(parsed.get("ok", false) && int(parsed.get("type", 0)) == 3 && int(parsed.get("flags", 0)) == 2, "MQTT QoS1 PUBLISH")
   print("✓ core.os.net.mqtt self-test passed")
}
