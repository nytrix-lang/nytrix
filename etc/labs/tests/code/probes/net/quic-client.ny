;; Manual QUIC v1 and HTTP/3 interoperability check against an external IPv4 peer.
;; It needs to return one small HTTP 200
;; response on the requested path and support zero QPACK dynamic capacity.
;; Pass the expected body directly or as @path to preserve trailing newlines.
;; This probe exercises happy-path transfer without a loss simulator.
use core
use core.os.args as cli
use core.os.fs (file_read)
use core.os.net (quic_tls_udp_handshake, quic_h3_request_packets, qpack_state_new)
use core.os.net.socket (udp_socket, udp_sendto, udp_recvfrom_info, close_socket, ipv4_parse)
use core.os.net.x509 (x509_load_roots, x509_load_system_roots)
use core.math.bin (bytes_to_str, str_to_bytes)
use core.os.net.tls13 (tls13_random_bytes)
use core.str (startswith, str_slice)
use core.os.net.quic (quic_datagram_split, quic_derive_packet_keys, quic_unprotect_packet,
   quic_varint_decode_bytes, quic_stream_frame_parse, quic_crypto_frame_parse,
   _quic_tls_zeroize_state, _quic_wipe_packet_keys)
use core.os.net.h3 (h3_response_new, h3_response_feed)

fn skip_vars(list payload,int pos,int count) int {
   mut i=0
   while i<count {
      def row=quic_varint_decode_bytes(payload,pos)
      if !row.get("ok",false) { return -1 }
      pos=int(row.get("next",0))
      i+=1
   }
   pos
}

fn response_frames(list payload,dict response,int offset) dict {
   mut p=0
   while p<payload.len {
      def start=p
      def typ=quic_varint_decode_bytes(payload,p)
      if !typ.get("ok",false) { break }
      p=int(typ.get("next",0))
      def kind=int(typ.get("value",0))
      if kind==0||kind==1||kind==30 { continue }
      if kind==2||kind==3 {
         p=skip_vars(payload,p,2)
         if p<0 { break }
         def count=quic_varint_decode_bytes(payload,p)
         if !count.get("ok",false)||int(count.get("value",0))>256 { break }
         p=skip_vars(payload,int(count.get("next",0)),1+2*int(count.get("value",0))+(kind==3?3:0))
      } elif kind==6 {
         def crypto=quic_crypto_frame_parse(payload,start)
         if !crypto.get("ok",false) { break }
         p=int(crypto.get("consumed",-1))
      } elif kind==24 {
         p=skip_vars(payload,p,2)
         if p<0||p>=payload.len { break }
         def n=int(payload[p])
         if n<1||n>20 { break }
         p+=1+n+16
      } elif kind>=8&&kind<=15 {
         def stream=quic_stream_frame_parse(payload,start)
         if !stream.get("ok",false) { break }
         p=int(stream.get("consumed",-1))
         if int(stream.get("stream_id",-1))!=0 { continue }
         if int(stream.get("offset",-1))!=offset { break }
         def data=stream.get("data",[])
         def fed=h3_response_feed(response,bytes_to_str(data),stream.get("fin",false))
         if !fed.get("ok",false) { return {"ok":false} }
         response=fed.get("state",response)
         offset+=data.len
      } elif kind==16||kind==18||kind==19||kind==25 {
         p=skip_vars(payload,p,1)
      } elif kind==17 {
         p=skip_vars(payload,p,2)
      } else { break }
      if p<=start||p>payload.len { break }
   }
   mut result=dict()
   result["ok"]=true
   result["response"]=response
   result["offset"]=offset
   result
}

assert(cli.argc()==7||(cli.argc()==8&&cli.argv(7)=="retry"),
   "usage: quic-client.ny -- peer-ip port ca.pem hostname path expected-body [retry]")
def peer_ip=cli.argv(1)
assert(ipv4_parse(peer_ip)!=0,"peer-ip must be an IPv4 address")
def port=int(cli.argv(2))
assert(port>0&&port<=65535,"valid UDP port")
def ca_path=cli.argv(3)
def roots=ca_path=="-"?x509_load_system_roots():x509_load_roots(ca_path,"")
assert(ca_path=="-"||roots.len>0,"configured PEM trust anchors")
def host=cli.argv(4)
def path=cli.argv(5)
def expected_arg=cli.argv(6)
def expected=startswith(expected_arg,"@") ?
unwrap(file_read(str_slice(expected_arg,1,expected_arg.len))) : expected_arg
assert(host.len>0&&path.len>0&&expected.len<=4096,"valid test request")
def fd=udp_socket()
assert(fd>=0,"UDP socket")
def cid=tls13_random_bytes(8)
def hs=quic_tls_udp_handshake(fd,peer_ip,port,host,tls13_random_bytes(8),cid,roots,5000)

if !hs.get("ok",false) {
   close_socket(fd)
   print("QUIC_FAILED error="+to_str(hs.get("error"))+" stage="+to_str(hs.get("stage"))+
      " tls_stage="+to_str(hs.get("tls_stage"))+" cause="+to_str(hs.get("cause_stage"))+
      " message_type="+to_str(hs.get("message_type",-1))+
      " certificate_stage="+to_str(hs.get("certificate_stage",""))+
      " certificate_error="+to_str(hs.get("certificate_error",dict()))+
      " certificate_index="+to_str(hs.get("certificate_index",-1))+
      " certificate_parse_error="+to_str(hs.get("certificate_parse_error",dict()))+
      " certificate="+to_str(hs.get("certificate",dict()))+
      " close="+to_str(hs.get("close_code"))+" reason="+to_str(hs.get("close_reason")))
   exit(1)
}

def req=quic_h3_request_packets(hs.get("state",dict()),qpack_state_new(0),0,"GET",host,path)
assert(req.get("ok",false),"HTTP/3 packet assembly")
for packet in req.get("packets",[]) {
   assert(udp_sendto(fd,peer_ip,port,bytes_to_str(packet))==packet.len,"send HTTP/3 datagram")
}

def state=hs.get("state",dict())
def suite=int(state.get("suite",0))
def keys=quic_derive_packet_keys(suite,hs.get("application_keys",dict()).get("server_app_secret",[]))
assert(keys.get("ok",false),"server QUIC packet keys")
mut response=h3_response_new(4096)
mut highest=-1
mut offset=0
mut i=0
while i<20&&!response.get("complete",false) {
   def received=udp_recvfrom_info(fd,65535,250)
   i+=1
   if !received.get("ok",false)||str(received.get("ip",""))!=peer_ip||int(received.get("port",0))!=port { continue }
   def split=quic_datagram_split(str_to_bytes(received.get("data","")))
   for packet in split.get("packets",[]) {
      if packet.len<9||(int(packet.get(0,0))&128)!=0 { continue }
      def decoded=quic_unprotect_packet(keys.get("key",[]),keys.get("iv",[]),keys.get("hp",[]),packet,
         1+cid.len,false,suite,highest)
      if !decoded.get("ok",false) { continue }
      highest=max(highest,int(decoded.get("packet_number",-1)))
      def frames=response_frames(decoded.get("plaintext",[]),response,offset)
      assert(frames.get("ok",false),"decode HTTP/3 response frames")
      response=frames.get("response",response)
      offset=int(frames.get("offset",offset))
   }
}

close_socket(fd)
_quic_wipe_packet_keys(keys)
_=_quic_tls_zeroize_state(state)
assert(cli.argc()==7||hs.get("retry_seen",false),"peer issued a validated QUIC Retry")
assert(response.get("complete",false),"receive HTTP/3 response")
def response_status=str(response.get("headers",dict()).get(":status",""))
def response_body=str(response.get("body",""))
assert(response_status=="200","HTTP/3 status 200")

if response_body!=expected {
   print("HTTP3_BODY_MISMATCH actual_bytes="+to_str(str_to_bytes(response_body).len)+
      " expected_bytes="+to_str(str_to_bytes(expected).len)+
      " headers="+to_str(response.get("headers",dict())))
}

assert(response_body==expected,"HTTP/3 response body matches the oracle")
print("QUIC_HTTP3_ROUNDTRIP_OK")
