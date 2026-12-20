;; Keywords: net tftp rfc1350 udp transfer
;; Bounded RFC 1350 packet codec and IPv4 stop-and-wait client.
;; References:
;; - core.os.net
;; - RFC 1350
module core.os.net.tftp(tftp_parse_packet, tftp_request, tftp_download, tftp_upload)
use core
use core.str (_substr)
use core.os.net.bytes (net_str_be16, net_str_u16)
use core.str (lower, find, chr)
use core.math.bin (bytes_to_str)
use core.os.net.socket (udp_socket, udp_sendto, udp_recvfrom_info, close_socket,
   gethostbyname, ipv4_format)
use core.os.net.err (NET_OK, NET_EINVAL, NET_EPROTO, NET_EIO, NET_ETIMEDOUT, NET_EOVERFLOW)

def TFTP_DATA_MAX = 512
def TFTP_FILE_MAX = 16777216

fn tftp_parse_packet(str packet) dict {
   "Decode a TFTP DATA, ACK, ERROR, or OACK datagram without reading past its bounds."
   ;; A UDP datagram cannot carry more than 65,507 payload bytes over IPv4.
   ;; Enforce the transport bound here too, since callers may invoke this
   ;; public parser directly with data that did not come from udp_recvfrom.
   if packet.len < 2 || packet.len > 65507 {
      return {"ok": false, "error": packet.len > 65507 ? NET_EOVERFLOW : NET_EPROTO, "opcode": 0}
   }
   def op = net_str_be16(packet, 0)
   if op == 3 {
      if packet.len < 4 || packet.len > 516 { return {"ok": false, "error": NET_EPROTO, "opcode": op} }
      return {"ok": true, "error": NET_OK, "opcode": op, "block": net_str_be16(packet, 2), "data": _substr(packet, 4, packet.len)}
   }
   if op == 4 {
      if packet.len != 4 { return {"ok": false, "error": NET_EPROTO, "opcode": op} }
      return {"ok": true, "error": NET_OK, "opcode": op, "block": net_str_be16(packet, 2)}
   }
   if op == 5 {
      if packet.len < 5 || load8(packet, packet.len - 1) != 0 { return {"ok": false, "error": NET_EPROTO, "opcode": op} }
      return {"ok": true, "error": NET_OK, "opcode": op, "code": net_str_be16(packet, 2), "message": _substr(packet, 4, packet.len - 1)}
   }
   if op == 6 {
      if packet.len < 4 || load8(packet, packet.len - 1) != 0 { return {"ok": false, "error": NET_EPROTO, "opcode": op} }
      return {"ok": true, "error": NET_OK, "opcode": op, "options": _substr(packet, 2, packet.len)}
   }
   {"ok": false, "error": NET_EPROTO, "opcode": op}
}

fn tftp_request(int opcode, str filename, str mode="octet") str {
   "Build a bounded RRQ or WRQ with no optional extensions."
   def m = lower(mode)
   if (opcode != 1 && opcode != 2) || filename.len == 0 || filename.len > 255 ||
   find(filename, "\r") >= 0 || find(filename, "\n") >= 0 ||
   (m != "octet" && m != "netascii") { return "" }
   mut i = 0
   while i < filename.len { if load8(filename, i) == 0 { return "" } i += 1 }
   net_str_u16(opcode) + filename + chr(0) + m + chr(0)
}

fn _tftp_ack(int block) str { net_str_u16(4) + net_str_u16(block) }

fn _tftp_error(int code, str message) str { net_str_u16(5) + net_str_u16(code) + message + chr(0) }

fn _tftp_resolve(str host) str {
   if host.len == 0 { return "" }
   if find(host, ".") >= 0 && gethostbyname(host) == 0 { return "" }
   if gethostbyname(host) == 0 { return "" }
   ipv4_format(gethostbyname(host))
}

fn tftp_download(str host, str filename, int timeout_ms=3000, int max_bytes=TFTP_FILE_MAX, int port=69) dict {
   "Download using a locked server transfer-ID, block ACK validation, and bounded retransmission."
   if max_bytes <= 0 || max_bytes > TFTP_FILE_MAX || port < 1 || port > 65535 { return {"ok": false, "error": NET_EINVAL, "data": ""} }
   def ip = _tftp_resolve(host)
   def req = tftp_request(1, filename)
   if ip.len == 0 || req.len == 0 { return {"ok": false, "error": NET_EINVAL, "data": ""} }
   def fd = udp_socket()
   if fd < 0 { return {"ok": false, "error": NET_EIO, "data": ""} }
   if udp_sendto(fd, ip, port, req) != req.len { _ = close_socket(fd) return {"ok": false, "error": NET_EIO, "data": ""} }
   mut tid = 0
   mut last_block = 0
   mut expected = 1
   mut data = ""
   mut retries = 0
   mut finished = false
   while !finished {
      def received = udp_recvfrom_info(fd, 2048, timeout_ms)
      if !received.get("ok", false) {
         retries += 1
         if retries > 4 { _ = close_socket(fd) return {"ok": false, "error": NET_ETIMEDOUT, "data": ""} }
         if tid == 0 { _ = udp_sendto(fd, ip, port, req) }
         else { _ = udp_sendto(fd, ip, tid, _tftp_ack(last_block)) }
      } else {
         retries = 0
         def from_ip = to_str(received.get("ip", ""))
         def from_port = int(received.get("port", 0))
         def packet = to_str(received.get("data", ""))
         if tid == 0 { if from_ip != ip || from_port < 1 { _ = close_socket(fd) return {"ok": false, "error": NET_EPROTO, "data": ""} } tid = from_port }
         if from_ip != ip || from_port != tid { _ = udp_sendto(fd, from_ip, from_port, _tftp_error(5, "Unknown transfer ID")) }
         else {
            def parsed = tftp_parse_packet(packet)
            if !parsed.get("ok", false) { _ = close_socket(fd) return {"ok": false, "error": NET_EPROTO, "data": ""} }
            def op = int(parsed.get("opcode", 0))
            if op == 5 { _ = close_socket(fd) return {"ok": false, "error": NET_EPROTO, "remote_error": parsed.get("message", ""), "data": ""} }
            if op != 3 { _ = close_socket(fd) return {"ok": false, "error": NET_EPROTO, "data": ""} }
            def block = int(parsed.get("block", -1))
            if block == expected {
               mut chunk=""
               if is_str(parsed.get("data", "")) { chunk=parsed.get("data", "") }
               if chunk.len > max_bytes - data.len { _ = close_socket(fd) return {"ok": false, "error": NET_EOVERFLOW, "data": ""} }
               data = data + chunk
               last_block = block
               expected = (expected + 1) % 65536
               _ = udp_sendto(fd, ip, tid, _tftp_ack(block))
               if chunk.len < TFTP_DATA_MAX { finished = true }
            } elif block == last_block { _ = udp_sendto(fd, ip, tid, _tftp_ack(last_block)) }
            else { _ = close_socket(fd) return {"ok": false, "error": NET_EPROTO, "data": ""} }
         }
      }
   }
   _ = close_socket(fd)
   {"ok": true, "error": NET_OK, "data": data}
}

fn tftp_upload(str host, str filename, str data, int timeout_ms=3000, int port=69) dict {
   "Upload with stop-and-wait DATA blocks and strict ACK sequencing."
   if data.len > TFTP_FILE_MAX { return {"ok": false, "error": NET_EOVERFLOW} }
   if port < 1 || port > 65535 { return {"ok": false, "error": NET_EINVAL} }
   def ip = _tftp_resolve(host)
   def req = tftp_request(2, filename)
   if ip.len == 0 || req.len == 0 { return {"ok": false, "error": NET_EINVAL} }
   def fd = udp_socket()
   if fd < 0 { return {"ok": false, "error": NET_EIO} }
   if udp_sendto(fd, ip, port, req) != req.len { _ = close_socket(fd) return {"ok": false, "error": NET_EIO} }
   mut tid = 0
   mut block = 0
   mut offset = 0
   mut retries = 0
   mut waiting_ack = true
   mut last_packet = req
   mut last_count = TFTP_DATA_MAX
   mut done = false
   while !done {
      if !waiting_ack {
         block = (block + 1) % 65536
         def count = (data.len - offset) < TFTP_DATA_MAX ? (data.len - offset) : TFTP_DATA_MAX
         last_count = count
         last_packet = net_str_u16(3) + net_str_u16(block) + _substr(data, offset, offset + count)
         if udp_sendto(fd, ip, tid == 0 ? port : tid, last_packet) != last_packet.len { _ = close_socket(fd) return {"ok": false, "error": NET_EIO} }
         offset += count
         waiting_ack = true
      }
      def received = udp_recvfrom_info(fd, 1024, timeout_ms)
      if !received.get("ok", false) {
         retries += 1
         if retries > 4 { _ = close_socket(fd) return {"ok": false, "error": NET_ETIMEDOUT} }
         _ = udp_sendto(fd, ip, tid == 0 ? port : tid, last_packet)
      } else {
         def from_ip = to_str(received.get("ip", ""))
         def from_port = int(received.get("port", 0))
         if tid == 0 { if from_ip != ip || from_port < 1 { _ = close_socket(fd) return {"ok": false, "error": NET_EPROTO} } tid = from_port }
         if from_ip != ip || from_port != tid { _ = close_socket(fd) return {"ok": false, "error": NET_EPROTO} }
         def ack = tftp_parse_packet(to_str(received.get("data", "")))
         if !ack.get("ok", false) || int(ack.get("opcode", 0)) != 4 || int(ack.get("block", -1)) != block {
            _ = close_socket(fd)
            return {"ok": false, "error": NET_EPROTO}
         }
         retries = 0
         waiting_ack = false
         if block > 0 && last_count < TFTP_DATA_MAX { done = true }
      }
   }
   _ = close_socket(fd)
   {"ok": true, "error": NET_OK, "bytes": data.len}
}

#main {
   def d = tftp_parse_packet(bytes_to_str([0, 3, 0, 1]) + "abc")
   def a = tftp_parse_packet(bytes_to_str([0, 4, 0, 2]))
   assert(d.get("ok", false) && int(d.get("block", 0)) == 1, "TFTP DATA parse")
   assert(a.get("ok", false) && int(a.get("block", 0)) == 2, "TFTP ACK parse")
   assert(!tftp_parse_packet(bytes_to_str([0, 4, 0])).get("ok", false), "reject truncated ACK")
   assert(tftp_request(1, "readme") == bytes_to_str([0, 1]) + "readme" + chr(0) + "octet" + chr(0), "TFTP RRQ encode")
   print("✓ core.os.net.tftp self-test passed")
}
