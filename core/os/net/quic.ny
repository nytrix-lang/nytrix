;; Keywords: net quic rfc9000 http3 rfc9114 varint
;; QUIC v1 packet protection, TLS 1.3 handshake, bounded loss helpers,
;; datagram packet splitting, and HTTP/3 request packetization.
;; UDP sockets supply datagrams; this module owns connection IDs, packet-number
;; spaces, CRYPTO reassembly, ACK/loss state, and packet protection per connection.
;; References:
;; - core.os.net
;; - RFC 9000
;; - RFC 9114
module core.os.net.quic(quic_varint_decode, quic_varint_encode,
   quic_varint_decode_bytes, quic_varint_encode_bytes, quic_parse_header,
   quic_initial_keys, quic_protect_initial, quic_unprotect_initial,
   quic_derive_packet_keys, quic_protect_packet, quic_unprotect_packet,
   quic_parse_long_header, quic_crypto_frame_encode, quic_crypto_frame_parse,
   quic_crypto_frames_parse, quic_crypto_reassemble,
   quic_datagram_split,
   quic_retry_integrity_tag, quic_retry_validate, quic_retry_packet,
   quic_retry_token_issue, quic_retry_token_validate,
   quic_server_initial_gate,
   quic_transport_parameters_parse,
   quic_tls_client_state_new, quic_tls_accept_server_initial,
   quic_tls_accept_retry,
   quic_tls_accept_server_hello, quic_tls_accept_handshake_packet,
   quic_tls_accept_handshake_message, quic_tls_client_finished_packet,
   quic_tls_udp_handshake,
   quic_stream_frame_encode, quic_stream_frame_parse,
   quic_client_initial,
   quic_ack_encode, quic_ack_parse, quic_recovery_new, quic_recovery_track,
   quic_recovery_ack, quic_recovery_expired, quic_stream_store,
   quic_stream_read, h3_parse_frame, h3_encode_frame)
use core
use core.str (_substr)
use core.os.net.bytes (net_cat, net_bytes_eq, net_quic_varint)
use core.math.bin (bytes_to_str, bytes_to_hex)
use core.math.hash.hkdf (hkdf_extract, hkdf_expand_label)
use core.math.cipher.block.mode.gcm (gcm_encrypt, gcm_decrypt)
use core.math.cipher.symmetric.aes (aes_init, aes_encrypt_block, v_ct_eq_bytes, v_zeroize)
use core.math.cipher.symmetric.poly1305 (chacha20_poly1305_encrypt, chacha20_poly1305_decrypt)
use core.math.cipher.symmetric.chacha20 (chacha20_encrypt)
use core.math.hash (sha256_hmac, sha256_bytes, sha384_bytes)
use core.math.ct (ct_eq)
use core.os.net.tls13 (tls13_random_bytes, tls13_client_hello_quic,
   tls13_handshake_message, tls13_parse_server_hello, tls13_derive_handshake_keys,
   tls13_parse_encrypted_extensions, tls13_parse_certificate,
   tls13_parse_certificate_verify, tls13_parse_finished,
   tls13_verify_certificate_verify, tls13_verify_finished,
   tls13_derive_application_keys, tls13_finished_data, _t_normalize_roots)
use core.os.net.x509 (x509_parse_der, x509_verify_chain_with_roots,
   x509_load_system_roots)
use core.os.net.x509_crl (x509_verify_chain_with_crls)
use core.math.public_key.ecc.montgomery (x25519_clamp, x25519_public_key,
   x25519_derive_shared)
use core.os.net.socket (udp_sendto, udp_recvfrom_info)
use core.os.clock as qclock
use core.os.net.err (NET_OK, NET_EINVAL, NET_EPROTO, NET_EOVERFLOW, NET_EAGAIN,
   NET_EUNSUP, NET_ENOTFOUND)

def QUIC_MAX_VARINT=4611686018427387903
def QUIC_MAX_PACKET=65527

fn _q_list(any data) list<int> {
   if is_list(data) { return data }
   if !is_str(data) && !is_bytes(data) { return [] }
   mut out=list(data.len)
   __list_set_len(out,data.len)
   mut i=0
   while i<data.len {
      out[i]=load8(data,i)&255
      i+=1
   }
   out
}

fn _q_nonce(list iv,int pn) list<int> {
   if iv.len!=12||pn<0||pn>QUIC_MAX_VARINT { return [] }
   mut be=list(8)
   __list_set_len(be,8)
   mut i=0
   while i<8 { be[i]=(pn>>(8*(7-i)))&255 i+=1 }
   mut out=list(12)
   __list_set_len(out,12)
   i=0
   while i<4 {
      out[i]=iv[i]
      i+=1
   }
   i=0
   while i<8 {
      out[4+i]=(int(iv[4+i])&255)^(int(be[i])&255)
      i+=1
   }
   out
}

fn _q_var_bytes(int value) list<int> { quic_varint_encode_bytes(value) }

fn quic_initial_keys(list destination_cid,bool server=false) dict {
   "Derive QUIC v1 Initial secrets and AES-128-GCM/header-protection keys(RFC 9001 §5.2)."
   if destination_cid.len<1||destination_cid.len>20 { return {"ok":false,"error":NET_EINVAL} }
   def salt=[56,118,44,247,245,89,52,179,77,23,154,230,164,200,12,173,204,187,127,10]
   def initial=hkdf_extract("sha256",salt,destination_cid)
   def label=server?"server in":"client in"
   def secret=hkdf_expand_label("sha256",initial,label,[],32)
   def key=hkdf_expand_label("sha256",secret,"quic key",[],16)
   def iv=hkdf_expand_label("sha256",secret,"quic iv",[],12)
   def hp=hkdf_expand_label("sha256",secret,"quic hp",[],16)
   if secret.len!=32||key.len!=16||iv.len!=12||hp.len!=16 { return {"ok":false,"error":NET_EPROTO} }
   {"ok":true,"secret":secret,"key":key,"iv":iv,"hp":hp,"suite":4865}
}

fn _q_pn_len(int pn) int {
   if pn<0||pn>QUIC_MAX_VARINT { return 0 }
   if pn<256 { return 1 }
   if pn<65536 { return 2 }
   if pn<16777216 { return 3 }
   4
}

fn _q_decode_packet_number(int truncated,int pn_len,int largest_received) int {
   "Reconstruct a full QUIC packet number from its truncated wire value(RFC 9000 §17.1)."
   if truncated<0||pn_len<1||pn_len>4||largest_received< -1||
   largest_received>=QUIC_MAX_VARINT { return -1 }
   def expected=largest_received+1
   def window=1<<(pn_len*8)
   def half=window>>1
   def mask=window-1
   mut candidate=(expected&(~mask))|truncated
   if candidate<=expected-half&&candidate+window<=QUIC_MAX_VARINT { candidate+=window }
   elif candidate>expected+half&&candidate>=window { candidate-=window }
   if candidate<0||candidate>QUIC_MAX_VARINT { return -1 }
   candidate
}

fn _q_pn_bytes(int pn,int n) list<int> {
   mut out=list(n)
   __list_set_len(out,n)
   mut i=0
   while i<n {
      out[n-1-i]=(pn>>(8*i))&255
      i+=1
   }
   out
}

fn quic_derive_packet_keys(int suite,list traffic_secret) dict {
   "Derive RFC 9001/9369 QUIC packet-protection keys from a TLS 1.3 traffic secret."
   mut hash="sha256"
   mut key_len=16
   if suite==4866 { hash="sha384" key_len=32 }
   elif suite==4867 { hash="sha256" key_len=32 }
   elif suite!=4865 { return {"ok":false,"error":NET_EUNSUP} }
   def hlen=hash=="sha384"?48:32
   if traffic_secret.len!=hlen { return {"ok":false,"error":NET_EINVAL} }
   def key=hkdf_expand_label(hash,traffic_secret,"quic key",[],key_len)
   def iv=hkdf_expand_label(hash,traffic_secret,"quic iv",[],12)
   def hp=hkdf_expand_label(hash,traffic_secret,"quic hp",[],key_len)
   if key.len!=key_len||iv.len!=12||hp.len!=key_len {
      _=v_zeroize(key)
      _=v_zeroize(iv)
      _=v_zeroize(hp)
      return {"ok":false,"error":NET_EPROTO}
   }
   {"ok":true,"suite":suite,"key":key,"iv":iv,"hp":hp}
}

fn _q_hp_mask(int suite,list hp,list sample) list<int> {
   if sample.len!=16 { return [] }
   if suite==4867 {
      if hp.len!=32 { return [] }
      def counter=(int(sample[0])&255)|((int(sample[1])&255)<<8)|((int(sample[2])&255)<<16)|((int(sample[3])&255)<<24)
      mut nonce=list(12)
      __list_set_len(nonce,12)
      mut i=0
      while i<12 { nonce[i]=sample[4+i] i+=1 }
      def block=chacha20_encrypt(hp,nonce,counter,[0,0,0,0,0])
      if !is_list(block)||block.len!=5 { return [] }
      block
   } elif suite==4865||suite==4866 {
      if (suite==4865&&hp.len!=16)||(suite==4866&&hp.len!=32) { return [] }
      aes_encrypt_block(aes_init(hp),sample)
   } else { [] }
}

fn _q_seal(int suite,list key,list nonce,list aad,list plaintext) list {
   if suite==4865||suite==4866 { return gcm_encrypt(key,nonce,aad,plaintext) }
   if suite==4867 { return chacha20_poly1305_encrypt(key,nonce,aad,plaintext) }
   []
}

fn _q_open(int suite,list key,list nonce,list aad,list ciphertext,list tag) any {
   if suite==4865||suite==4866 { return gcm_decrypt(key,nonce,aad,ciphertext,tag) }
   if suite==4867 { return chacha20_poly1305_decrypt(key,nonce,aad,ciphertext,tag) }
   nil
}

fn _q_read_var(list data,int pos) dict {
   quic_varint_decode_bytes(data,pos)
}

fn quic_transport_parameters_parse(list encoded,list original_dcid,
   list initial_source_cid,list retry_source_cid=[],bool retry_seen=false) dict {
   "Parse and validate server QUIC transport parameters against the observed connection IDs."
   if encoded.len>65535||original_dcid.len>20||initial_source_cid.len>20||retry_source_cid.len>20 {
      return {"ok":false,"error":NET_EPROTO}
   }
   mut parameters={}
   mut p=0
   mut count=0
   while p<encoded.len {
      def id=_q_read_var(encoded,p)
      if !id.get("ok",false) { return {"ok":false,"error":NET_EPROTO} }
      p=int(id.get("next",p))
      def size=_q_read_var(encoded,p)
      if !size.get("ok",false) { return {"ok":false,"error":NET_EPROTO} }
      p=int(size.get("next",p))
      def n=int(size.get("value",0))
      def param_id=int(id.get("value",-1))
      if n<0||n>encoded.len-p||parameters.has(to_str(param_id)) { return {"ok":false,"error":NET_EPROTO} }
      mut value=[]
      mut i=0
      while i<n { value=value.append(int(encoded[p+i])&255) i+=1 }
      p+=n
      if param_id==2&&n!=16 { return {"ok":false,"error":NET_EPROTO} }
      if (param_id==0||param_id==15||param_id==16)&&n>20 { return {"ok":false,"error":NET_EPROTO} }
      if param_id==12&&n!=0 { return {"ok":false,"error":NET_EPROTO} }
      if param_id==13 {
         if n<41||n>61 { return {"ok":false,"error":NET_EPROTO} }
         def cid_len=int(value[24])&255
         if cid_len>20||n!=41+cid_len { return {"ok":false,"error":NET_EPROTO} }
      }
      if param_id==1||param_id==3||param_id==4||param_id==5||param_id==6||
      param_id==7||param_id==8||param_id==9||param_id==10||param_id==11||param_id==14 {
         def number=_q_read_var(value,0)
         if !number.get("ok",false)||int(number.get("next",0))!=n { return {"ok":false,"error":NET_EPROTO} }
         def numeric=int(number.get("value",0))
         if param_id==3&&numeric<1200 { return {"ok":false,"error":NET_EPROTO} }
         if param_id==10&&numeric>20 { return {"ok":false,"error":NET_EPROTO} }
         if param_id==11&&numeric>=16384 { return {"ok":false,"error":NET_EPROTO} }
         if param_id==14&&numeric<2 { return {"ok":false,"error":NET_EPROTO} }
      }
      parameters[to_str(param_id)]=value
      count+=1
      if count>64 { return {"ok":false,"error":NET_EOVERFLOW} }
   }
   if !parameters.has("15")||!net_bytes_eq(parameters["15"],initial_source_cid) {
      return {"ok":false,"error":NET_EPROTO,"reason":"initial_source_connection_id"}
   }
   if !parameters.has("0")||!net_bytes_eq(parameters["0"],original_dcid) {
      return {"ok":false,"error":NET_EPROTO,"reason":"original_destination_connection_id"}
   }
   if retry_seen {
      if !parameters.has("16")||!net_bytes_eq(parameters["16"],retry_source_cid) {
         return {"ok":false,"error":NET_EPROTO,"reason":"retry_source_connection_id"}
      }
   } elif parameters.has("16") {
      return {"ok":false,"error":NET_EPROTO,"reason":"unexpected_retry_source_connection_id"}
   }
   {"ok":true,"error":NET_OK,"parameters":parameters}
}

fn quic_parse_long_header(list packet) dict {
   "Parse the QUIC long header through the protected packet-number offset and declared packet boundary."
   if packet.len<7||packet.len>QUIC_MAX_PACKET { return {"ok":false,"error":NET_EPROTO} }
   def first=int(packet[0])&255
   if (first&128)==0||(first&64)==0 { return {"ok":false,"error":NET_EPROTO} }
   def version=((int(packet[1])&255)<<24)|((int(packet[2])&255)<<16)|((int(packet[3])&255)<<8)|(int(packet[4])&255)
   mut p=5
   def dcid_len=int(packet[p])&255
   p+=1
   if dcid_len>20||p+dcid_len+1>packet.len { return {"ok":false,"error":NET_EPROTO} }
   mut dcid=[]
   mut i=0
   while i<dcid_len { dcid=dcid.append(int(packet[p+i])&255) i+=1 }
   p+=dcid_len
   def scid_len=int(packet[p])&255
   p+=1
   if scid_len>20||p+scid_len>packet.len { return {"ok":false,"error":NET_EPROTO} }
   mut scid=[]
   i=0
   while i<scid_len { scid=scid.append(int(packet[p+i])&255) i+=1 }
   p+=scid_len
   def packet_type=(first>>4)&3
   mut token=[]
   if version!=0&&packet_type==0 {
      def token_len=_q_read_var(packet,p)
      if !token_len.get("ok",false) { return token_len }
      p=int(token_len["next"])
      def token_size=int(token_len["value"])
      if token_size>packet.len-p { return {"ok":false,"error":NET_EPROTO} }
      i=0
      while i<token_size { token=token.append(int(packet[p+i])&255) i+=1 }
      p+=token_size
   }
   if version==0 { return {"ok":true,"version":version,"packet_type":packet_type,"dcid":dcid,"scid":scid,"next":p,"packet_end":packet.len} }
   if packet_type==3 {
      if packet.len-p<16 { return {"ok":false,"error":NET_EPROTO} }
      mut retry_token=[]
      mut retry_tag=[]
      i=p
      while i<packet.len-16 { retry_token=retry_token.append(int(packet[i])&255) i+=1 }
      i=packet.len-16
      while i<packet.len { retry_tag=retry_tag.append(int(packet[i])&255) i+=1 }
      return {"ok":true,"version":version,"packet_type":packet_type,"dcid":dcid,
         "scid":scid,"token":retry_token,"tag":retry_tag,"next":p,"packet_end":packet.len}
   }
   def length=_q_read_var(packet,p)
   if !length.get("ok",false) { return length }
   p=int(length["next"])
   def packet_end=p+int(length["value"])
   if int(length["value"])<17||packet_end>packet.len { return {"ok":false,"error":NET_EPROTO} }
   {"ok":true,"version":version,"packet_type":packet_type,"dcid":dcid,"scid":scid,
      "token":token,"pn_offset":p,"packet_end":packet_end,"payload_length":length["value"]}
}

fn quic_datagram_split(list datagram,int max_packets=16) dict {
   "Split a coalesced QUIC datagram using long-header Length fields; a short-header packet consumes the remainder."
   if datagram.len==0||datagram.len>QUIC_MAX_PACKET||max_packets<1||max_packets>64 {
      return {"ok":false,"error":NET_EINVAL,"packets":[]}
   }
   mut packets=[]
   mut pos=0
   while pos<datagram.len {
      if packets.len>=max_packets { return {"ok":false,"error":NET_EOVERFLOW,"packets":[]} }
      def first=int(datagram[pos])&255
      mut end=datagram.len
      if (first&128)!=0 {
         mut remainder=[]
         mut i=pos
         while i<datagram.len { remainder=remainder.append(int(datagram[i])&255) i+=1 }
         def parsed=quic_parse_long_header(remainder)
         if !parsed.get("ok",false) { return {"ok":false,"error":NET_EPROTO,"packets":[]} }
         end=pos+int(parsed.get("packet_end",0))
         if end<=pos||end>datagram.len { return {"ok":false,"error":NET_EPROTO,"packets":[]} }
      }
      mut packet=[]
      mut i=pos
      while i<end { packet=packet.append(int(datagram[i])&255) i+=1 }
      packets=packets.append(packet)
      pos=end
   }
   {"ok":true,"error":NET_OK,"packets":packets}
}

fn quic_retry_integrity_tag(list original_dcid,list retry_without_tag) list<int> {
   "Compute the QUIC v1 Retry integrity tag over the RFC 9001 pseudo-packet."
   if original_dcid.len>20||retry_without_tag.len<7||retry_without_tag.len>QUIC_MAX_PACKET { return [] }
   def key=[190,12,105,11,159,102,87,90,29,118,107,84,227,104,200,78]
   def nonce=[70,21,153,211,93,99,43,242,35,152,37,187]
   mut aad=[original_dcid.len]
   aad=net_cat(aad,original_dcid)
   aad=net_cat(aad,retry_without_tag)
   def sealed=gcm_encrypt(key,nonce,aad,[])
   if !is_list(sealed)||sealed.len!=2||sealed[1].len!=16 { return [] }
   sealed[1]
}

fn quic_retry_validate(list original_dcid,list packet) dict {
   if packet.len<23 { return {"ok":false,"error":NET_EPROTO} }
   def parsed=quic_parse_long_header(packet)
   if !parsed.get("ok",false)||int(parsed.get("version",0))!=1||int(parsed.get("packet_type",-1))!=3 { return {"ok":false,"error":NET_EPROTO} }
   def split=packet.len-16
   mut without_tag=[]
   mut received_tag=[]
   mut i=0
   while i<split { without_tag=without_tag.append(int(packet[i])&255) i+=1 }
   while i<packet.len { received_tag=received_tag.append(int(packet[i])&255) i+=1 }
   def expected=quic_retry_integrity_tag(original_dcid,without_tag)
   if expected.len!=16||received_tag.len!=16 { return {"ok":false,"error":NET_EPROTO} }
   if v_ct_eq_bytes(expected,received_tag)!=1 { return {"ok":false,"error":NET_EPROTO} }
   {"ok":true,"header":parsed,"token":parsed.get("token",[]),"new_destination_cid":parsed.get("scid",[])}
}

fn quic_retry_packet(list destination_cid,list source_cid,list token,list original_dcid) list<int> {
   "Create a QUIC v1 Retry packet. Token construction and peer binding are caller responsibilities."
   if destination_cid.len>20||source_cid.len>20||original_dcid.len>20||token.len>65535 { return [] }
   mut packet=[240,0,0,0,1,destination_cid.len]
   packet=net_cat(packet,destination_cid)
   packet=net_cat(packet,[source_cid.len])
   packet=net_cat(packet,source_cid)
   packet=net_cat(packet,token)
   def tag=quic_retry_integrity_tag(original_dcid,packet)
   if tag.len!=16 { return [] }
   net_cat(packet,tag)
}

fn quic_retry_token_issue(list secret,str peer_ip,int peer_port,list original_dcid,
   int now_seconds,list retry_source_cid=[]) list<int> {
   "Create a stateless address-validation token bound to peer address, port, time, and original DCID."
   if secret.len<16||peer_ip.len==0||peer_port<1||peer_port>65535||original_dcid.len>20||
   retry_source_cid.len>20||now_seconds<0 { return [] }
   def version=retry_source_cid.len>0?2:1
   mut token=[version]
   mut t=list(8)
   __list_set_len(t,8)
   mut i=0
   while i<8 { t[i]=(now_seconds>>(8*(7-i)))&255 i+=1 }
   token=net_cat(token,t)
   token=net_cat(token,[original_dcid.len])
   token=net_cat(token,original_dcid)
   if version==2 {
      token=net_cat(token,[retry_source_cid.len])
      token=net_cat(token,retry_source_cid)
   }
   mut bound=[]
   i=0
   while i<peer_ip.len { bound=bound.append(load8(peer_ip,i)&255) i+=1 }
   bound=net_cat(bound,[(peer_port>>8)&255,peer_port&255])
   def mac=sha256_hmac(secret,net_cat(token,bound))
   net_cat(token,mac)
}

fn quic_retry_token_validate(list secret,list token,str peer_ip,int peer_port,int now_seconds,int max_age_seconds=30) dict {
   if secret.len<16||peer_ip.len==0||peer_port<1||peer_port>65535||now_seconds<0||
   max_age_seconds<1||token.len<42||token.len>83||(int(token[0])!=1&&int(token[0])!=2) {
      return {"ok":false,"error":NET_EPROTO,"stage":"header"}
   }
   def version=int(token[0])
   def odcid_len=int(token[9])&255
   if odcid_len>20 { return {"ok":false,"error":NET_EPROTO,"stage":"length"} }
   mut prefix_len=10+odcid_len
   mut retry_source_cid=[]
   if version==2 {
      if prefix_len>=token.len { return {"ok":false,"error":NET_EPROTO,"stage":"length"} }
      def retry_len=int(token[prefix_len])&255
      prefix_len+=1
      if retry_len<1||retry_len>20||prefix_len+retry_len+32!=token.len {
         return {"ok":false,"error":NET_EPROTO,"stage":"length"}
      }
      mut j=0
      while j<retry_len { retry_source_cid=retry_source_cid.append(int(token[prefix_len+j])&255) j+=1 }
      prefix_len+=retry_len
   } elif token.len!=prefix_len+32 { return {"ok":false,"error":NET_EPROTO,"stage":"length"} }
   mut issued=0
   mut i=1
   while i<9 { issued=(issued<<8)|(int(token[i])&255) i+=1 }
   if issued>now_seconds||now_seconds-issued>max_age_seconds { return {"ok":false,"error":NET_EPROTO,"stage":"age","issued":issued} }
   mut body=[]
   i=0
   while i<prefix_len { body=body.append(int(token[i])&255) i+=1 }
   mut bound=[]
   i=0
   while i<peer_ip.len { bound=bound.append(load8(peer_ip,i)&255) i+=1 }
   bound=net_cat(bound,[(peer_port>>8)&255,peer_port&255])
   def expected=sha256_hmac(secret,net_cat(body,bound))
   mut diff=0
   i=0
   while i<32 { diff=diff|((int(expected[i])&255)^(int(token[prefix_len+i])&255)) i+=1 }
   if diff!=0 { return {"ok":false,"error":NET_EPROTO,"stage":"mac"} }
   mut odcid=[]
   i=10
   while i<10+odcid_len { odcid=odcid.append(int(token[i])&255) i+=1 }
   {"ok":true,"original_dcid":odcid,"retry_source_cid":retry_source_cid,"issued_at":issued}
}

fn quic_server_initial_gate(list secret,str peer_ip,int peer_port,list retry_scid,
   list packet,int now_seconds,int max_age_seconds=30) dict {
   "Stateless QUIC v1 address validation: issue Retry for an unvalidated Initial, or authenticate a token-bearing Initial and recover its ClientHello."
   if secret.len<16||peer_ip.len==0||peer_port<1||peer_port>65535||retry_scid.len<1||
   retry_scid.len>20||packet.len<1200||packet.len>QUIC_MAX_PACKET||now_seconds<0||max_age_seconds<1 {
      return {"ok":false,"error":NET_EINVAL,"action":"drop"}
   }
   def header=quic_parse_long_header(packet)
   if !header.get("ok",false)||int(header.get("version",0))!=1||
   int(header.get("packet_type",-1))!=0||int(header.get("packet_end",0))!=packet.len {
      return {"ok":false,"error":NET_EPROTO,"action":"drop"}
   }
   def original_dcid=header.get("dcid",[])
   def client_scid=header.get("scid",[])
   if original_dcid.len<1||original_dcid.len>20||client_scid.len>20 {
      return {"ok":false,"error":NET_EPROTO,"action":"drop"}
   }
   def token=header.get("token",[])
   if token.len==0 {
      def issued=quic_retry_token_issue(secret,peer_ip,peer_port,original_dcid,now_seconds,retry_scid)
      if issued.len==0 { return {"ok":false,"error":NET_EPROTO,"action":"drop"} }
      def retry=quic_retry_packet(client_scid,retry_scid,issued,original_dcid)
      if retry.len==0||retry.len>packet.len {
         return {"ok":false,"error":NET_EPROTO,"action":"drop"}
      }
      return {"ok":true,"error":NET_OK,"action":"retry","packet":retry,
         "token":issued,"original_dcid":original_dcid,"client_scid":client_scid}
   }
   def validated=quic_retry_token_validate(secret,token,peer_ip,peer_port,now_seconds,max_age_seconds)
   if !validated.get("ok",false) { return {"ok":false,"error":NET_EPROTO,"action":"drop","token_error":validated} }
   if validated.get("retry_source_cid",[])!=retry_scid||original_dcid!=retry_scid {
      return {"ok":false,"error":NET_EPROTO,"action":"drop","stage":"retry_connection_id"}
   }
   ;; A server opens the peer's client-direction Initial keys. The `server`
   ;; selector on this codec means the packet sender's key direction.
   def opened=quic_unprotect_initial(original_dcid,packet,false)
   if !opened.get("ok",false) { return {"ok":false,"error":NET_EPROTO,"action":"drop","stage":"initial_auth"} }
   def parsed_frames=_quic_initial_crypto(opened.get("plaintext",[]))
   if !parsed_frames.get("ok",false)||parsed_frames.get("frames",[]).len==0 {
      return {"ok":false,"error":NET_EPROTO,"action":"drop","stage":"initial_frames"}
   }
   def reassembled=quic_crypto_reassemble([],[],parsed_frames.get("frames",[]),0)
   if !reassembled.get("ok",false)||reassembled.get("messages",[]).len==0 {
      return {"ok":false,"error":NET_EPROTO,"action":"drop","stage":"client_hello_reassembly"}
   }
   def client_hello=reassembled.get("messages",[])[0]
   def message=tls13_handshake_message(client_hello)
   if !message.get("ok",false)||int(message.get("type",-1))!=1 {
      return {"ok":false,"error":NET_EPROTO,"action":"drop","stage":"client_hello"}
   }
   {"ok":true,"error":NET_OK,"action":"accept","header":header,
      "original_dcid":validated.get("original_dcid",[]),"client_scid":client_scid,
      "destination_cid":original_dcid,"packet_number":opened.get("packet_number",-1),
      "crypto":reassembled.get("buffer",[]),"client_hello":client_hello}
}

fn quic_crypto_frame_encode(int offset,list data) list<int> {
   if offset<0||offset>QUIC_MAX_VARINT||data.len>QUIC_MAX_PACKET { return [] }
   mut out=_q_var_bytes(6)
   out=net_cat(out,_q_var_bytes(offset))
   out=net_cat(out,_q_var_bytes(data.len))
   net_cat(out,data)
}

fn quic_crypto_frame_parse(list payload,int pos=0) dict {
   def typ=_q_read_var(payload,pos)
   if !typ.get("ok",false) { return typ }
   if int(typ["value"])!=6 { return {"ok":false,"error":NET_EPROTO} }
   def offset=_q_read_var(payload,int(typ["next"]))
   if !offset.get("ok",false) { return offset }
   def length=_q_read_var(payload,int(offset["next"]))
   if !length.get("ok",false) { return length }
   def start=int(length["next"])
   def n=int(length["value"])
   if n>QUIC_MAX_PACKET||start+n>payload.len||int(offset["value"])+n>QUIC_MAX_VARINT { return {"ok":false,"error":NET_EPROTO} }
   mut data=[]
   mut i=0
   while i<n { data=data.append(int(payload[start+i])&255) i+=1 }
   {"ok":true,"offset":offset["value"],"data":data,"consumed":start+n}
}

fn quic_stream_frame_encode(int stream_id,int offset,list data,bool fin=false) list<int> {
   if stream_id<0||stream_id>QUIC_MAX_VARINT||offset<0||offset>QUIC_MAX_VARINT||data.len>QUIC_MAX_PACKET||offset+data.len>QUIC_MAX_VARINT { return [] }
   mut out=_q_var_bytes(fin?15:14)
   out=net_cat(out,_q_var_bytes(stream_id))
   out=net_cat(out,_q_var_bytes(offset))
   out=net_cat(out,_q_var_bytes(data.len))
   net_cat(out,data)
}

fn quic_stream_frame_parse(list payload,int pos=0) dict {
   def typ=_q_read_var(payload,pos)
   if !typ.get("ok",false) { return typ }
   def t=int(typ["value"])
   if t<8||t>15 { return {"ok":false,"error":NET_EPROTO} }
   def stream_id=_q_read_var(payload,int(typ["next"]))
   if !stream_id.get("ok",false) { return stream_id }
   mut p=int(stream_id["next"])
   mut offset=0
   if (t&4)!=0 {
      def off=_q_read_var(payload,p)
      if !off.get("ok",false) { return off }
      offset=int(off["value"])
      p=int(off["next"])
   }
   mut n=payload.len-p
   if (t&2)!=0 {
      def len=_q_read_var(payload,p)
      if !len.get("ok",false) { return len }
      p=int(len["next"])
      n=int(len["value"])
   }
   if n<0||n>QUIC_MAX_PACKET||p+n>payload.len||offset+n>QUIC_MAX_VARINT { return {"ok":false,"error":NET_EPROTO} }
   mut data=[]
   mut i=0
   while i<n { data=data.append(int(payload[p+i])&255) i+=1 }
   {"ok":true,"stream_id":stream_id["value"],"offset":offset,"fin":(t&1)!=0,
      "data":data,"consumed":p+n}
}

fn quic_protect_initial(list destination_cid,list source_cid,int packet_number,
   list plaintext,list token=[],bool server=false) dict {
   "Create and apply QUIC v1 Initial AEAD and AES header protection. This emits an Initial packet, not an entire datagram coalescer."
   _quic_protect_initial_for(destination_cid,destination_cid,source_cid,packet_number,
      plaintext,token,server)
}

fn _quic_protect_initial_for(list secret_cid,list destination_cid,list source_cid,
   int packet_number,list plaintext,list token=[],bool server=false) dict {
   def keys=quic_initial_keys(secret_cid,server)
   def pn_len=_q_pn_len(packet_number)
   if !keys.get("ok",false)||destination_cid.len>20||source_cid.len>20||token.len>65535||
   pn_len==0||plaintext.len>QUIC_MAX_PACKET-96 { return {"ok":false,"error":NET_EINVAL} }
   mut header=[192|(pn_len-1),0,0,0,1,destination_cid.len]
   header=net_cat(header,destination_cid)
   header=net_cat(header,[source_cid.len])
   header=net_cat(header,source_cid)
   header=net_cat(header,_q_var_bytes(token.len))
   header=net_cat(header,token)
   def packet_len=pn_len+plaintext.len+16
   header=net_cat(header,_q_var_bytes(packet_len))
   def pn_offset=header.len
   header=net_cat(header,_q_pn_bytes(packet_number,pn_len))
   def sealed=gcm_encrypt(keys["key"],_q_nonce(keys["iv"],packet_number),header,plaintext)
   if !is_list(sealed)||sealed.len!=2 { return {"ok":false,"error":NET_EPROTO} }
   mut packet=net_cat(header,net_cat(sealed[0],sealed[1]))
   def sample_offset=pn_offset+4
   if sample_offset+16>packet.len { return {"ok":false,"error":NET_EPROTO} }
   mut sample=list(16)
   __list_set_len(sample,16)
   mut i=0
   while i<16 {
      sample[i]=packet[sample_offset+i]
      i+=1
   }
   def mask=aes_encrypt_block(aes_init(keys["hp"]),sample)
   if !is_list(mask)||mask.len<5 { return {"ok":false,"error":NET_EPROTO} }
   packet[0]=(int(packet[0])&255)^((int(mask[0])&15))
   i=0
   while i<pn_len {
      packet[pn_offset+i]=(int(packet[pn_offset+i])&255)^(int(mask[i+1])&255)
      i+=1
   }
   {"ok":true,"packet":packet,"packet_number":packet_number,"pn_offset":pn_offset}
}

fn quic_client_initial(str host,list destination_cid,list source_cid,int packet_number=0) dict {
   "Create a CSPRNG-backed TLS 1.3 ClientHello in a padded QUIC v1 Initial datagram."
   if host.len==0||destination_cid.len<1||destination_cid.len>20||source_cid.len>20||packet_number<0||packet_number>QUIC_MAX_VARINT { return {"ok":false,"error":NET_EINVAL} }
   def random=tls13_random_bytes(32)
   mut raw_private=tls13_random_bytes(32)
   if random.len!=32||raw_private.len!=32 { raw_private=v_zeroize(raw_private) return {"ok":false,"error":NET_EPROTO} }
   mut private=x25519_clamp(raw_private)
   raw_private=v_zeroize(raw_private)
   def public=x25519_public_key(private)
   if private.len!=32||public.len!=32 { private=v_zeroize(private) return {"ok":false,"error":NET_EPROTO} }
   def hello=tls13_client_hello_quic(host,random,public,source_cid)
   if hello.len<4 { private=v_zeroize(private) return {"ok":false,"error":NET_EPROTO} }
   def crypto=quic_crypto_frame_encode(0,hello)
   if crypto.len==0 { private=v_zeroize(private) return {"ok":false,"error":NET_EPROTO} }
   mut plaintext=crypto
   mut protected=quic_protect_initial(destination_cid,source_cid,packet_number,plaintext)
   mut rounds=0
   while protected.get("ok",false)&&protected["packet"].len<1200&&rounds<3 {
      def padding=1200-protected["packet"].len
      mut i=0
      while i<padding { plaintext=plaintext.append(0) i+=1 }
      protected=quic_protect_initial(destination_cid,source_cid,packet_number,plaintext)
      rounds+=1
   }
   if !protected.get("ok",false)||protected["packet"].len<1200 { private=v_zeroize(private) return {"ok":false,"error":NET_EPROTO} }
   {"ok":true,"packet":protected["packet"],"destination_cid":destination_cid,
      "source_cid":source_cid,"packet_number":packet_number,"client_random":random,
      "ephemeral_private":private,"ephemeral_public":public,"client_hello":hello,
      "crypto":plaintext,"token":[],"keys":quic_initial_keys(destination_cid,false)}
}

fn _quic_retry_initial(dict original,list destination_cid,list token) dict {
   def source_cid=original.get("source_cid",[])
   def hello=original.get("client_hello",[])
   if destination_cid.len>20||token.len>65535||hello.len<4||source_cid.len>20 { return {"ok":false,"error":NET_EPROTO} }
   def crypto=quic_crypto_frame_encode(0,hello)
   mut plaintext=crypto
   mut protected=quic_protect_initial(destination_cid,source_cid,0,plaintext,token)
   mut rounds=0
   while protected.get("ok",false)&&protected["packet"].len<1200&&rounds<3 {
      def padding=1200-protected["packet"].len
      mut i=0
      while i<padding { plaintext=plaintext.append(0) i+=1 }
      protected=quic_protect_initial(destination_cid,source_cid,0,plaintext,token)
      rounds+=1
   }
   if !protected.get("ok",false)||protected["packet"].len<1200 { return {"ok":false,"error":NET_EPROTO} }
   mut result=original
   result["packet"]=protected["packet"]
   result["destination_cid"]=destination_cid
   result["packet_number"]=0
   result["crypto"]=plaintext
   result["token"]=token
   result["keys"]=quic_initial_keys(destination_cid,false)
   result
}

fn quic_tls_accept_retry(dict state,list packet) dict {
   "Validate one QUIC Retry and rebuild the TLS ClientHello Initial using its token and CID."
   if to_str(state.get("stage",""))!="wait_server_hello"||state.get("retry_seen",false) {
      return {"ok":false,"error":NET_EPROTO,"stage":"retry_state","state":state}
   }
   def client=state.get("client",dict())
   def header=quic_parse_long_header(packet)
   if !header.get("ok",false)||int(header.get("version",0))!=1||
   int(header.get("packet_type",-1))!=3||
   header.get("dcid",[])!=client.get("source_cid",[]) {
      return {"ok":false,"error":NET_EPROTO,"stage":"retry_header","state":state}
   }
   def original_dcid=state.get("original_destination_cid",[])
   def checked=quic_retry_validate(original_dcid,packet)
   if !checked.get("ok",false) {
      return {"ok":false,"error":NET_EPROTO,"stage":"retry_integrity","state":state}
   }
   def rebuilt=_quic_retry_initial(client,checked.get("new_destination_cid",[]),
      checked.get("token",[]))
   if !rebuilt.get("ok",false) {
      return {"ok":false,"error":NET_EPROTO,"stage":"retry_rebuild","state":state}
   }
   mut dict next=state
   next["client"]=rebuilt
   next["transcript"]=rebuilt.get("client_hello",[])
   next["retry_source_cid"]=header.get("scid",[])
   next["retry_seen"]=true
   {"ok":true,"error":NET_OK,"state":next,"token":checked.get("token",[]),
      "original_destination_cid":original_dcid,
      "destination_cid":checked.get("new_destination_cid",[]),
      "retry_source_cid":header.get("scid",[])}
}

fn quic_tls_client_state_new(str host,list destination_cid,list source_cid) dict {
   "Start a TLS 1.3-over-QUIC client at Initial encryption level."
   def client=quic_client_initial(host,destination_cid,source_cid)
   if !client.get("ok",false) { return client }
   {"ok":true,"stage":"wait_server_hello","client":client,
      "transcript":client.get("client_hello",[]),"server_crypto":[],
      "handshake_keys":dict(),"suite":0,"error":NET_OK,
      "original_destination_cid":destination_cid,"server_cid":[],
      "retry_source_cid":[],"retry_seen":false}
}

fn quic_tls_accept_server_hello(dict state,list message) dict {
   if to_str(state.get("stage",""))!="wait_server_hello" { return {"ok":false,"error":NET_EPROTO,"state":state} }
   def parsed_message=tls13_handshake_message(message)
   if !parsed_message.get("ok",false)||int(parsed_message.get("type",-1))!=2 {
      return _quic_tls_server_hello_error(state,NET_EPROTO)
   }
   def server_hello=tls13_parse_server_hello(parsed_message.get("body",[]))
   if !server_hello.get("ok",false)||server_hello.get("hrr",false)||int(server_hello.get("group",-1))!=29 {
      return _quic_tls_server_hello_error(state,NET_EUNSUP)
   }
   def client=state.get("client",dict())
   mut private=client.get("ephemeral_private",[])
   def shared=x25519_derive_shared(private,server_hello.get("key_share",[]))
   private=v_zeroize(private)
   client["ephemeral_private"]=private
   if shared.len!=32 { _=v_zeroize(shared) return _quic_tls_server_hello_error(state,NET_EPROTO) }
   def transcript=net_cat(state.get("transcript",[]),message)
   def suite=int(server_hello.get("suite",0))
   def transcript_hash=suite==4866?sha384_bytes(transcript):sha256_bytes(transcript)
   def keys=tls13_derive_handshake_keys(suite,shared,transcript_hash)
   shared=v_zeroize(shared)
   if !keys.get("ok",false) { return _quic_tls_server_hello_error(state,NET_EPROTO) }
   state["handshake_keys"]=keys
   def server_packet_keys=quic_derive_packet_keys(suite,keys.get("server_hs_secret",[]))
   def client_packet_keys=quic_derive_packet_keys(suite,keys.get("client_hs_secret",[]))
   if !server_packet_keys.get("ok",false)||!client_packet_keys.get("ok",false) {
      _quic_wipe_packet_keys(server_packet_keys)
      _quic_wipe_packet_keys(client_packet_keys)
      return _quic_tls_server_hello_error(state,NET_EPROTO)
   }
   ;; TLS record keys use the raw "key"/"iv" labels. QUIC packet protection
   ;; requires the distinct "quic key"/"quic iv" derivations.
   _=v_zeroize(keys.get("early_secret",[]))
   _=v_zeroize(keys.get("server_key",[]))
   _=v_zeroize(keys.get("server_iv",[]))
   _=v_zeroize(keys.get("client_key",[]))
   _=v_zeroize(keys.get("client_iv",[]))
   keys["server_key"]=server_packet_keys.get("key",[])
   keys["server_iv"]=server_packet_keys.get("iv",[])
   keys["client_key"]=client_packet_keys.get("key",[])
   keys["client_iv"]=client_packet_keys.get("iv",[])
   keys["server_hp"]=server_packet_keys.get("hp",[])
   keys["client_hp"]=client_packet_keys.get("hp",[])
   state["client"]=client
   state["transcript"]=transcript
   state["handshake_keys"]=keys
   state["suite"]=suite
   state["server_hello"]=message
   state["stage"]="wait_encrypted_extensions"
   {"ok":true,"error":NET_OK,"state":state,"stage":state["stage"],"suite":suite}
}

fn _quic_wipe_packet_keys(dict keys) {
   _=v_zeroize(keys.get("key",[]))
   _=v_zeroize(keys.get("iv",[]))
   _=v_zeroize(keys.get("hp",[]))
}

fn _quic_tls_server_hello_error(dict state,int code) dict {
   {"ok":false,"error":code,"tls_stage":"wait_server_hello","state":_quic_tls_zeroize_state(state)}
}

fn _quic_tls_hash(int suite,list transcript) list<int> {
   if suite==4866 { sha384_bytes(transcript) } else { sha256_bytes(transcript) }
}

fn quic_tls_accept_handshake_message(dict state,list message,list roots=[],str host="",list crls=[]) dict {
   "Consume one complete TLS handshake message from QUIC CRYPTO data."
   def parsed=tls13_handshake_message(message)
   if !parsed.get("ok",false) { return {"ok":false,"error":NET_EPROTO,"state":state} }
   def typ=int(parsed.get("type",-1))
   def body=parsed.get("body",[])
   def stage=to_str(state.get("stage",""))
   def suite=int(state.get("suite",0))
   if suite==0 { return {"ok":false,"error":NET_EPROTO,"state":state} }
   mut transcript=state.get("transcript",[])
   if stage=="wait_encrypted_extensions"&&typ==8 {
      def ee=tls13_parse_encrypted_extensions(body)
      if !ee.get("ok",false)||to_str(ee.get("alpn",""))!="h3" {
         return {"ok":false,"error":NET_EPROTO,"state":state}
      }
      if !ee.get("quic_transport_parameters_seen",false) { return {"ok":false,"error":NET_EPROTO,"state":state} }
      def tp=quic_transport_parameters_parse(ee.get("quic_transport_parameters",[]),
         state.get("original_destination_cid",[]),state.get("server_cid",[]),
         state.get("retry_source_cid",[]),state.get("retry_seen",false))
      if !tp.get("ok",false) { return {"ok":false,"error":NET_EPROTO,"state":state,"transport_parameters":tp} }
      state["transport_parameters"]=tp.get("parameters",dict())
      state["alpn"]=ee.get("alpn","")
      state["transcript"]=net_cat(transcript,message)
      state["stage"]="wait_certificate_request_or_certificate"
      return {"ok":true,"error":NET_OK,"state":state,"stage":state["stage"]}
   }
   if (stage=="wait_certificate_request_or_certificate"||stage=="wait_certificate")&&typ==13 {
      ;; CertificateRequest is accepted only with an empty extension vector; client
      ;; authentication is unsupported, but the message still participates in the transcript.
      if body.len<1||int(body[0])!=0||body.len!=1 { return {"ok":false,"error":NET_EUNSUP,"state":state} }
      state["transcript"]=net_cat(transcript,message)
      state["stage"]="wait_certificate"
      return {"ok":true,"error":NET_OK,"state":state,"stage":state["stage"]}
   }
   if (stage=="wait_certificate_request_or_certificate"||stage=="wait_certificate")&&typ==11 {
      def certmsg=tls13_parse_certificate(body)
      if !certmsg.get("ok",false) {
         return {"ok":false,"error":NET_EPROTO,"state":state,
            "certificate_stage":"tls_certificate_message","certificate_error":certmsg}
      }
      def certificate_der=certmsg.get("certificates",[])
      if certificate_der.len==0||certificate_der.len>8||host.len==0 {
         return {"ok":false,"error":NET_EINVAL,"state":state,
            "certificate_stage":"certificate_list_bounds","certificate_count":certificate_der.len}
      }
      mut list<dict> chain=[]
      mut cert_index=0
      while cert_index<certificate_der.len {
         def parsed_cert=x509_parse_der(certificate_der[cert_index])
         if !parsed_cert.get("ok",false) {
            return {"ok":false,"error":NET_EPROTO,"state":state,
               "certificate_stage":"x509_parse_der","certificate_index":cert_index,
               "certificate_parse_error":parsed_cert}
         }
         chain=chain.append(parsed_cert)
         cert_index+=1
      }
      def trust=_t_normalize_roots(roots)
      if !trust.get("ok",false) {
         return {"ok":false,"error":NET_EPROTO,"state":state,
            "certificate_stage":"normalize_trust_roots","certificate_error":trust}
      }
      def verified=crls.len>0?x509_verify_chain_with_crls(chain,trust.get("roots",[]),crls,host,0,"tls_server"):
      x509_verify_chain_with_roots(chain,trust.get("roots",[]),host,0,"tls_server")
      if !verified.get("ok",false) { return {"ok":false,"error":NET_EPROTO,"state":state,"certificate":verified} }
      def leaf=chain[0]
      state["leaf_certificate"]=leaf
      state["certificate_chain_der"]=certificate_der
      state["parsed_certificate_chain"]=chain
      state["transcript"]=net_cat(transcript,message)
      state["stage"]="wait_certificate_verify"
      return {"ok":true,"error":NET_OK,"state":state,"stage":state["stage"]}
   }
   if stage=="wait_certificate_verify"&&typ==15 {
      def cv=tls13_parse_certificate_verify(body)
      if !cv.get("ok",false)||!tls13_verify_certificate_verify(state.get("leaf_certificate",dict()),
         int(cv.get("scheme",0)),_quic_tls_hash(suite,transcript),cv.get("signature",[])) {
         return {"ok":false,"error":NET_EPROTO,"state":state}
      }
      state["transcript"]=net_cat(transcript,message)
      state["stage"]="wait_finished"
      return {"ok":true,"error":NET_OK,"state":state,"stage":state["stage"]}
   }
   if stage=="wait_finished"&&typ==20 {
      def fin=tls13_parse_finished(body,suite)
      def hs=state.get("handshake_keys",dict())
      if !fin.get("ok",false)||!tls13_verify_finished(suite,hs.get("server_hs_secret",[]),
         _quic_tls_hash(suite,transcript),fin.get("verify_data",[])) {
         return {"ok":false,"error":NET_EPROTO,"state":state}
      }
      transcript=net_cat(transcript,message)
      def app=tls13_derive_application_keys(suite,hs.get("handshake_secret",[]),
         hs.get("client_hs_secret",[]),hs.get("server_hs_secret",[]),_quic_tls_hash(suite,transcript))
      if !app.get("ok",false) { return {"ok":false,"error":NET_EPROTO,"state":state} }
      def client_verify=tls13_finished_data(suite,hs.get("client_hs_secret",[]),_quic_tls_hash(suite,transcript))
      if client_verify.len==0 { return {"ok":false,"error":NET_EPROTO,"state":state} }
      mut client_finished=[20,(client_verify.len>>16)&255,(client_verify.len>>8)&255,client_verify.len&255]
      client_finished=net_cat(client_finished,client_verify)
      state["transcript"]=net_cat(transcript,client_finished)
      state["application_keys"]=app
      state["client_finished"]=client_finished
      state["stage"]="connected"
      def finished_packet=quic_tls_client_finished_packet(state)
      if !finished_packet.get("ok",false) { return {"ok":false,"error":NET_EPROTO,"state":state} }
      return {"ok":true,"error":NET_OK,"state":state,"stage":"connected",
         "client_finished":client_finished,"client_finished_packet":finished_packet.get("packet",[]),
         "application_keys":app}
   }
   {"ok":false,"error":NET_EPROTO,"state":state}
}

fn quic_tls_client_finished_packet(dict state) dict {
   "Encode and protect the TLS client Finished in a QUIC Handshake CRYPTO packet."
   if to_str(state.get("stage",""))!="connected" { return {"ok":false,"error":NET_EPROTO} }
   def message=state.get("client_finished",[])
   def crypto=quic_crypto_frame_encode(0,message)
   def client=state.get("client",dict())
   def dcid=state.get("server_cid",[])
   def scid=client.get("source_cid",[])
   def hs=state.get("handshake_keys",dict())
   def suite=int(state.get("suite",0))
   if crypto.len==0||dcid.len>20||scid.len>20 { return {"ok":false,"error":NET_EPROTO} }
   def server_packet_number=int(state.get("server_handshake_packet_number",-1))
   mut plaintext=crypto
   if server_packet_number>=0 {
      def ack=quic_ack_encode(server_packet_number,0,0,[])
      if ack.len==0 { return {"ok":false,"error":NET_EPROTO} }
      plaintext=net_cat(ack,crypto)
   }
   def length=2+plaintext.len+16
   mut header=[0xe0,0,0,0,1,dcid.len]
   header=net_cat(header,dcid)
   header=header.append(scid.len)
   header=net_cat(header,scid)
   header=net_cat(header,_q_var_bytes(length))
   def packet_number=int(state.get("client_handshake_packet_number",0))
   def protected=quic_protect_packet(hs.get("client_key",[]),hs.get("client_iv",[]),
      hs.get("client_hp",[]),header,packet_number,2,plaintext,true,suite)
   if !protected.get("ok",false) { return protected }
   {"ok":true,"packet":protected.get("packet",[]),"packet_number":packet_number,"crypto":crypto,
      "plaintext":plaintext,"acknowledged_server_packet":server_packet_number}
}

fn _quic_tls_initial_ack_packet(dict state,int server_packet_number,int client_packet_number) dict {
   if server_packet_number<0||client_packet_number<0 { return {"ok":false,"error":NET_EINVAL} }
   def client=state.get("client",dict())
   def dcid=state.get("server_cid",[])
   def scid=client.get("source_cid",[])
   def secret_cid=client.get("destination_cid",[])
   def token=client.get("token",[])
   if dcid.len>20||scid.len>20 { return {"ok":false,"error":NET_EPROTO} }
   def ack=quic_ack_encode(server_packet_number,0,0,[])
   def protected=_quic_protect_initial_for(secret_cid,dcid,scid,client_packet_number,ack,token,false)
   if !protected.get("ok",false) { return protected }
   {"ok":true,"packet":protected.get("packet",[]),"packet_number":client_packet_number}
}

fn _quic_tls_handshake_ack_packet(dict state,int server_packet_number,int client_packet_number) dict {
   if server_packet_number<0||client_packet_number<0||client_packet_number>QUIC_MAX_VARINT {
      return {"ok":false,"error":NET_EINVAL}
   }
   def client=state.get("client",dict())
   def dcid=state.get("server_cid",[])
   def scid=client.get("source_cid",[])
   def suite=int(state.get("suite",0))
   def hs=state.get("handshake_keys",dict())
   if dcid.len>20||scid.len>20 { return {"ok":false,"error":NET_EPROTO} }
   def ack=quic_ack_encode(server_packet_number,0,0,[])
   if ack.len==0 { return {"ok":false,"error":NET_EPROTO} }
   def length=2+ack.len+16
   mut header=[0xe0,0,0,0,1,dcid.len]
   header=net_cat(header,dcid)
   header=header.append(scid.len)
   header=net_cat(header,scid)
   header=net_cat(header,_q_var_bytes(length))
   def protected=quic_protect_packet(hs.get("client_key",[]),hs.get("client_iv",[]),
      hs.get("client_hp",[]),header,client_packet_number,2,ack,true,suite)
   if !protected.get("ok",false) { return protected }
   {"ok":true,"packet":protected.get("packet",[]),"packet_number":client_packet_number}
}

fn quic_tls_accept_handshake_packet(dict state,list datagram,list roots=[],str host="",list crls=[]) dict {
   "Authenticate a server Handshake packet, reassemble its CRYPTO bytes, and feed complete TLS messages."
   if to_str(state.get("stage",""))=="wait_server_hello" { return {"ok":false,"error":NET_EPROTO,"state":state} }
   def header=quic_parse_long_header(datagram)
   if !header.get("ok",false)||int(header.get("version",0))!=1||int(header.get("packet_type",-1))!=2 {
      return {"ok":false,"error":NET_EPROTO,"stage":"handshake_header","state":state}
   }
   def keys=state.get("handshake_keys",dict())
   def packet_end=int(header.get("packet_end",0))
   def pn_offset=int(header.get("pn_offset",0))
   if packet_end<1||packet_end>datagram.len||pn_offset<1 { return {"ok":false,"error":NET_EPROTO,"stage":"handshake_packet_bounds","state":state} }
   mut packet=[]
   mut i=0
   while i<packet_end { packet=packet.append(int(datagram[i])&255) i+=1 }
   def opened=quic_unprotect_packet(keys.get("server_key",[]),keys.get("server_iv",[]),
      keys.get("server_hp",keys.get("server_key",[])),packet,pn_offset,true,int(state.get("suite",0)),
      int(state.get("server_handshake_largest_received",-1)))
   if !opened.get("ok",false) { return {"ok":false,"error":NET_EPROTO,
         "stage":"handshake_decrypt","packet_number":opened.get("pn",-1),
         "packet_header":opened.get("header",[]),"state":state} }
   state["server_handshake_packet_number"]=opened.get("packet_number",-1)
   state["server_handshake_largest_received"]=opened.get("packet_number",-1)
   def crypto=_quic_initial_crypto(opened.get("plaintext",[]))
   if !crypto.get("ok",false) { return {"ok":false,"error":int(crypto.get("error",NET_EPROTO)),
         "stage":"handshake_frames","frame_type":crypto.get("frame_type",-1),"state":state} }
   def reassembled=quic_crypto_reassemble(state.get("handshake_crypto",[]),
      state.get("handshake_crypto_present",[]),crypto.get("frames",[]),
      int(state.get("handshake_consumed",0)))
   if !reassembled.get("ok",false) { return {"ok":false,"error":reassembled.get("error",NET_EPROTO),
         "stage":"handshake_crypto_merge","state":state} }
   def buffered=reassembled.get("buffer",[])
   def present=reassembled.get("present",[])
   state["handshake_crypto"]=buffered
   state["handshake_crypto_present"]=present
   mut consumed=int(state.get("handshake_consumed",0))
   def messages=reassembled.get("messages",[])
   if messages.len==0 { return {"ok":false,"error":NET_EAGAIN,"state":state} }
   mut accepted={"ok":false,"error":NET_EAGAIN,"state":state}
   mut count=0
   while count<messages.len {
      accepted=quic_tls_accept_handshake_message(state,messages[count],roots,host,crls)
      if !accepted.get("ok",false) {
         accepted["stage"]="handshake_message"
         accepted["tls_stage"]=to_str(state.get("stage",""))
         accepted["message_type"]=int(messages[count][0])
         return accepted
      }
      state=accepted.get("state",state)
      consumed=int(reassembled.get("consumed",consumed))
      state["handshake_consumed"]=consumed
      accepted["crypto_consumed"]=consumed
      count+=1
      if to_str(state.get("stage",""))=="connected" { return accepted }
   }
   accepted
}

fn quic_crypto_frames_parse(list plaintext) dict {
   "Parse the Initial/Handshake frame subset and retain every CRYPTO fragment in a packet."
   mut p=0
   mut steps=0
   mut frames=[]
   mut crypto_bytes=0
   while p<plaintext.len&&steps<1024 {
      def typ=_q_read_var(plaintext,p)
      if !typ.get("ok",false) { return typ }
      def frame_type=int(typ.get("value",-1))
      p=int(typ.get("next",p))
      if frame_type==0 {
         while p<plaintext.len&&(int(plaintext[p])&255)==0 { p+=1 }
         steps+=1
         continue
      }
      if frame_type==1 { steps+=1 continue }
      if frame_type==2||frame_type==3 {
         mut i=0
         mut ack_count=0
         while i<4 {
            def ack_value=_q_read_var(plaintext,p)
            if !ack_value.get("ok",false) { return ack_value }
            if i==2 { ack_count=int(ack_value.get("value",0)) }
            p=int(ack_value.get("next",p))
            i+=1
         }
         if ack_count>256 { return {"ok":false,"error":NET_EOVERFLOW} }
         i=0
         while i<ack_count {
            def gap=_q_read_var(plaintext,p)
            if !gap.get("ok",false) { return gap }
            p=int(gap.get("next",p))
            def range=_q_read_var(plaintext,p)
            if !range.get("ok",false) { return range }
            p=int(range.get("next",p))
            i+=1
         }
         if frame_type==3 {
            i=0
            while i<3 { def ecn=_q_read_var(plaintext,p) if !ecn.get("ok",false) { return ecn } p=int(ecn.get("next",p)) i+=1 }
         }
         steps+=1
         continue
      }
      if frame_type==6 {
         def offset=_q_read_var(plaintext,p)
         if !offset.get("ok",false) { return offset }
         p=int(offset.get("next",p))
         def length=_q_read_var(plaintext,p)
         if !length.get("ok",false) { return length }
         p=int(length.get("next",p))
         def n=int(length.get("value",0))
         if n<0||n>QUIC_MAX_PACKET||p+n>plaintext.len||int(offset.get("value",-1))+n>QUIC_MAX_VARINT {
            return {"ok":false,"error":NET_EPROTO}
         }
         mut data=[]
         mut i=0
         while i<n { data=data.append(int(plaintext[p+i])&255) i+=1 }
         crypto_bytes+=n
         if crypto_bytes>1048576||frames.len>=64 { return {"ok":false,"error":NET_EOVERFLOW} }
         frames=frames.append({"offset":offset.get("value",0),"data":data})
         p+=n
         steps+=1
         continue
      }
      if frame_type==0x1c||frame_type==0x1d {
         def close_code=_q_read_var(plaintext,p)
         if !close_code.get("ok",false) { return close_code }
         p=int(close_code.get("next",p))
         mut close_frame_type=0
         if frame_type==0x1c {
            def close_frame=_q_read_var(plaintext,p)
            if !close_frame.get("ok",false) { return close_frame }
            close_frame_type=int(close_frame.get("value",0))
            p=int(close_frame.get("next",p))
         }
         def reason_len=_q_read_var(plaintext,p)
         if !reason_len.get("ok",false) { return reason_len }
         p=int(reason_len.get("next",p))
         def reason_size=int(reason_len.get("value",-1))
         if reason_size<0||reason_size>plaintext.len-p { return {"ok":false,"error":NET_EPROTO} }
         mut reason=[]
         mut r=0
         while r<reason_size { reason=reason.append(int(plaintext[p+r])&255) r+=1 }
         return {"ok":false,"error":NET_EPROTO,"frame_type":frame_type,
            "close_code":close_code.get("value",0),"close_frame_type":close_frame_type,
            "close_reason":bytes_to_str(reason)}
      }
      return {"ok":false,"error":NET_EUNSUP,"frame_type":frame_type,"offset":p}
   }
   if steps>=1024 { return {"ok":false,"error":NET_EOVERFLOW} }
   {"ok":true,"frames":frames}
}

fn _quic_crypto_merge(list buffered,list present,int offset,list data) dict {
   if offset<0||offset>1048576||data.len>1048576||offset+data.len>1048576 {
      return {"ok":false,"error":NET_EOVERFLOW}
   }
   def target=offset+data.len
   def size=buffered.len>target?buffered.len:target
   mut list<int> out=list(size)
   mut list<int> seen=list(size)
   __list_set_len(out,size)
   __list_set_len(seen,size)
   mut i=0
   while i<buffered.len {
      out[i]=int(buffered[i])&255
      if i<present.len { seen[i]=int(present[i])&1 }
      i+=1
   }
   i=0
   while i<data.len {
      def at=offset+i
      def byte=int(data[i])&255
      if int(seen[at])!=0&&int(out[at])!=byte { return {"ok":false,"error":NET_EPROTO} }
      out[at]=byte
      seen[at]=1
      i+=1
   }
   {"ok":true,"buffer":out,"present":seen}
}

fn _quic_crypto_messages(list buffered,list present,int consumed) dict {
   if consumed<0||consumed>buffered.len||present.len<buffered.len { return {"ok":false,"error":NET_EPROTO} }
   mut messages=[]
   mut p=consumed
   while p+4<=buffered.len&&messages.len<16 {
      if int(present[p])==0||int(present[p+1])==0||int(present[p+2])==0||int(present[p+3])==0 { break }
      def length=4+((int(buffered[p+1])&255)<<16)+((int(buffered[p+2])&255)<<8)+(int(buffered[p+3])&255)
      if length>1048576 { return {"ok":false,"error":NET_EOVERFLOW} }
      if p+length>buffered.len { break }
      mut i=p
      mut complete=true
      while i<p+length { if int(present[i])==0 { complete=false break } i+=1 }
      if !complete { break }
      mut message=[]
      i=p
      while i<p+length { message=message.append(int(buffered[i])&255) i+=1 }
      messages=messages.append(message)
      p+=length
   }
   if messages.len==16&&p+4<=buffered.len { return {"ok":false,"error":NET_EOVERFLOW} }
   {"ok":true,"messages":messages,"consumed":p}
}

fn quic_crypto_reassemble(list buffered,list present,list fragments,int consumed=0) dict {
   if fragments.len>64 { return {"ok":false,"error":NET_EOVERFLOW} }
   mut merged_buffer=buffered
   mut merged_present=present
   mut i=0
   while i<fragments.len {
      def fragment=fragments[i]
      def merged=_quic_crypto_merge(merged_buffer,merged_present,
         int(fragment.get("offset",-1)),fragment.get("data",[]))
      if !merged.get("ok",false) { return merged }
      merged_buffer=merged.get("buffer",merged_buffer)
      merged_present=merged.get("present",merged_present)
      i+=1
   }
   def complete=_quic_crypto_messages(merged_buffer,merged_present,consumed)
   if !complete.get("ok",false) { return complete }
   {"ok":true,"buffer":merged_buffer,"present":merged_present,
      "messages":complete.get("messages",[]),"consumed":complete.get("consumed",consumed)}
}

fn _quic_initial_crypto(list plaintext) dict { quic_crypto_frames_parse(plaintext) }

fn quic_tls_accept_server_initial(dict state,list datagram) dict {
   "Authenticate a server Initial, extract CRYPTO data, and advance through ServerHello key derivation."
   if to_str(state.get("stage",""))!="wait_server_hello" { return {"ok":false,"error":NET_EPROTO,"state":state} }
   def header=quic_parse_long_header(datagram)
   if !header.get("ok",false)||int(header.get("version",0))!=1||int(header.get("packet_type",-1))!=0 { return {"ok":false,"error":NET_EPROTO,"stage":"initial_header","state":state} }
   def client=state.get("client",dict())
   def source_cid=client.get("source_cid",[])
   if header.get("dcid",[])!=source_cid { return {"ok":false,"error":NET_EPROTO,"stage":"initial_dcid","state":state} }
   def packet_end=int(header.get("packet_end",0))
   if packet_end<1||packet_end>datagram.len { return {"ok":false,"error":NET_EPROTO,"state":state} }
   mut packet=[]
   mut i=0
   while i<packet_end { packet=packet.append(int(datagram[i])&255) i+=1 }
   def opened=quic_unprotect_initial(client.get("destination_cid",[]),packet,true)
   if !opened.get("ok",false) {
      return {"ok":false,"error":NET_EPROTO,"stage":"initial_decrypt","state":state,
         "wire_dcid":header.get("dcid",[]),"expected_dcid":source_cid,
         "key_dcid":client.get("destination_cid",[]),"retry_seen":state.get("retry_seen",false)}
   }
   state["server_cid"]=header.get("scid",[])
   state["server_initial_packet_number"]=opened.get("packet_number",-1)
   def crypto=_quic_initial_crypto(opened.get("plaintext",[]))
   if !crypto.get("ok",false) { return {"ok":false,"error":int(crypto.get("error",NET_EPROTO)),
         "stage":"initial_frames","frame_type":crypto.get("frame_type",-1),
         "close_code":crypto.get("close_code",-1),"close_frame_type":crypto.get("close_frame_type",-1),
         "close_reason":crypto.get("close_reason",""),"state":state} }
   def reassembled=quic_crypto_reassemble(state.get("server_crypto",[]),
      state.get("server_crypto_present",[]),crypto.get("frames",[]),0)
   if !reassembled.get("ok",false) { return {"ok":false,"error":reassembled.get("error",NET_EPROTO),"stage":"initial_crypto_merge","state":state} }
   def current=reassembled.get("buffer",[])
   def present=reassembled.get("present",[])
   state["server_crypto"]=current
   state["server_crypto_present"]=present
   def messages=reassembled.get("messages",[])
   if messages.len==0 { return {"ok":false,"error":NET_EAGAIN,"state":state} }
   def accepted=quic_tls_accept_server_hello(state,messages[0])
   if !accepted.get("ok",false) { accepted["stage"]="server_hello_parse" return accepted }
   if messages.len>1 { return {"ok":false,"error":NET_EPROTO,"state":state} }
   accepted
}

fn quic_udp_initial_exchange(int fd,str ip,int port,str host,list destination_cid,
   list source_cid,int timeout_ms=3000) dict {
   "Send/retransmit a protected QUIC Initial, validate one Retry, and authenticate a server Initial response."
   if fd<0||port<1||port>65535||timeout_ms<1 { return {"ok":false,"error":NET_EINVAL} }
   mut initial=quic_client_initial(host,destination_cid,source_cid)
   if !initial.get("ok",false) { return initial }
   def start=qclock.monotonic_ns()
   def deadline=start+timeout_ms*1000000
   mut rto=250
   mut sent_count=0
   mut retry_seen=false
   mut original_dcid=destination_cid
   while qclock.monotonic_ns()<deadline&&sent_count<8 {
      def packet=initial.get("packet",[])
      if udp_sendto(fd,ip,port,bytes_to_str(packet))!=packet.len {
         initial["ephemeral_private"]=v_zeroize(initial.get("ephemeral_private",[]))
         return {"ok":false,"error":NET_EPROTO,"stage":"send"}
      }
      sent_count+=1
      mut wait_ms=rto
      def left=(deadline-qclock.monotonic_ns())/1000000
      if left<wait_ms { wait_ms=int(left) }
      if wait_ms<1 { wait_ms=1 }
      mut received=udp_recvfrom_info(fd,QUIC_MAX_PACKET,wait_ms)
      if !received.get("ok",false) { rto=rto*2 if rto>1000 { rto=1000 } continue }
      if to_str(received.get("ip",""))!=ip||int(received.get("port",0))!=port { continue }
      def response=_q_list(received["data"])
      def header=quic_parse_long_header(response)
      if !header.get("ok",false) { continue }
      if int(header.get("version",0))==0 {
         initial["ephemeral_private"]=v_zeroize(initial.get("ephemeral_private",[]))
         return {"ok":true,"kind":"version_negotiation","response":response,"client":initial}
      }
      if int(header.get("version",0))!=1 {
         initial["ephemeral_private"]=v_zeroize(initial.get("ephemeral_private",[]))
         return {"ok":false,"error":NET_EUNSUP,"stage":"version","version":header["version"]}
      }
      if int(header.get("packet_type",-1))==3 {
         if retry_seen||header.get("dcid",[])!=source_cid { continue }
         def checked=quic_retry_validate(original_dcid,response)
         if !checked.get("ok",false) { continue }
         retry_seen=true
         def next_initial=_quic_retry_initial(initial,checked.get("new_destination_cid",[]),checked.get("token",[]))
         if !next_initial.get("ok",false) {
            initial["ephemeral_private"]=v_zeroize(initial.get("ephemeral_private",[]))
            return {"ok":false,"error":NET_EPROTO,"stage":"retry_rebuild"}
         }
         initial=next_initial
         rto=250
         continue
      }
      if int(header.get("packet_type",-1))!=0 { continue }
      if header.get("dcid",[])!=source_cid { continue }
      def packet_end=int(header.get("packet_end",0))
      if packet_end<1||packet_end>response.len { continue }
      mut server_initial=[]
      mut i=0
      while i<packet_end { server_initial=server_initial.append(int(response[i])&255) i+=1 }
      def opened=quic_unprotect_initial(initial.get("destination_cid",destination_cid),server_initial,true)
      if !opened.get("ok",false) { continue }
      initial["ephemeral_private"]=v_zeroize(initial.get("ephemeral_private",[]))
      return {"ok":true,"kind":"server_initial","response":response,"header":header,
         "initial":opened,"client":{"client_random":initial["client_random"],
            "client_hello":initial["client_hello"],"source_cid":source_cid,
            "destination_cid":initial.get("destination_cid",destination_cid),"retry_seen":retry_seen}}
   }
   initial["ephemeral_private"]=v_zeroize(initial.get("ephemeral_private",[]))
   {"ok":false,"error":NET_EAGAIN,"stage":"receive_timeout","sent":sent_count,"retry_seen":retry_seen}
}

fn _quic_tls_zeroize_state(dict state) dict {
   mut client=state.get("client",dict())
   client["ephemeral_private"]=v_zeroize(client.get("ephemeral_private",[]))
   state["client"]=client
   mut hs=state.get("handshake_keys",dict())
   hs["early_secret"]=v_zeroize(hs.get("early_secret",[]))
   hs["handshake_secret"]=v_zeroize(hs.get("handshake_secret",[]))
   hs["client_hs_secret"]=v_zeroize(hs.get("client_hs_secret",[]))
   hs["server_hs_secret"]=v_zeroize(hs.get("server_hs_secret",[]))
   hs["client_key"]=v_zeroize(hs.get("client_key",[]))
   hs["client_iv"]=v_zeroize(hs.get("client_iv",[]))
   hs["client_hp"]=v_zeroize(hs.get("client_hp",[]))
   hs["server_key"]=v_zeroize(hs.get("server_key",[]))
   hs["server_iv"]=v_zeroize(hs.get("server_iv",[]))
   hs["server_hp"]=v_zeroize(hs.get("server_hp",[]))
   state["handshake_keys"]=hs
   mut app=state.get("application_keys",dict())
   app["master_secret"]=v_zeroize(app.get("master_secret",[]))
   app["client_app_secret"]=v_zeroize(app.get("client_app_secret",[]))
   app["server_app_secret"]=v_zeroize(app.get("server_app_secret",[]))
   app["client_key"]=v_zeroize(app.get("client_key",[]))
   app["client_iv"]=v_zeroize(app.get("client_iv",[]))
   app["server_key"]=v_zeroize(app.get("server_key",[]))
   app["server_iv"]=v_zeroize(app.get("server_iv",[]))
   state["application_keys"]=app
   state["transcript"]=[]
   state["server_crypto"]=[]
   state["handshake_crypto"]=[]
   state["client_finished"]=[]
   state["stage"]="closed"
   state
}

fn quic_tls_udp_handshake(int fd,str ip,int port,str host,list destination_cid,
   list source_cid,list roots=[],int timeout_ms=10000,list crls=[]) dict {
   "Drive the TLS 1.3 QUIC handshake over a UDP socket, including one Retry and client Finished."
   if fd<0||ip.len==0||port<1||port>65535||timeout_ms<1||destination_cid.len<1||
   destination_cid.len>20||source_cid.len>20 { return {"ok":false,"error":NET_EINVAL} }
   ;; Fail early without a trust store; an empty `roots` still selects the
   ;; cached, indexed system store during verification.
   if roots.len==0 && x509_load_system_roots().len==0 {
      return {"ok":false,"error":NET_ENOTFOUND,"stage":"load_roots"}
   }
   mut state=quic_tls_client_state_new(host,destination_cid,source_cid)
   if !state.get("ok",false) { return state }
   def deadline=qclock.monotonic_ns()+timeout_ms*1000000
   mut rto=250
   mut sends=0
   mut retry_seen=false
   mut initial_done=false
   mut next_initial_pn=0
   mut last_server_initial_acked=-1
   mut client_handshake_pn=0
   mut last_server_handshake_acked=-1
   while qclock.monotonic_ns()<deadline&&sends<12 {
      if !initial_done&&to_str(state.get("stage",""))=="wait_server_hello" {
         def initial=state.get("client",dict())
         mut list<int> outgoing=_q_list(initial.get("packet",[]))
         if next_initial_pn>0 {
            def retransmit=quic_protect_initial(initial.get("destination_cid",[]),
               initial.get("source_cid",[]),next_initial_pn,initial.get("crypto",[]),
               initial.get("token",[]))
            if !retransmit.get("ok",false) {
               state=_quic_tls_zeroize_state(state)
               return {"ok":false,"error":NET_EPROTO,"stage":"retransmit_initial","sent":sends}
            }
            outgoing=_q_list(retransmit.get("packet",[]))
         }
         if udp_sendto(fd,ip,port,bytes_to_str(outgoing))!=outgoing.len {
            state=_quic_tls_zeroize_state(state)
            return {"ok":false,"error":NET_EPROTO,"stage":"send_initial","sent":sends}
         }
         next_initial_pn+=1
         sends+=1
      }
      mut wait_ms=initial_done?1000:rto
      def left=(deadline-qclock.monotonic_ns())/1000000
      if left<wait_ms { wait_ms=int(left) }
      if wait_ms<1 { wait_ms=1 }
      def received=udp_recvfrom_info(fd,QUIC_MAX_PACKET,wait_ms)
      if !received.get("ok",false) {
         if !initial_done { rto=rto*2 if rto>1000 { rto=1000 } }
         continue
      }
      if to_str(received.get("ip",""))!=ip||int(received.get("port",0))!=port { continue }
      def datagram=_q_list(received.get("data",""))
      def split=quic_datagram_split(datagram)
      if !split.get("ok",false) { continue }
      def packets=split.get("packets",[])
      mut packet_index=0
      mut retry_received=false
      while packet_index<packets.len {
         def packet=packets[packet_index]
         def header=quic_parse_long_header(packet)
         if !header.get("ok",false) { packet_index+=1 continue }
         if int(header.get("version",0))==0 {
            state=_quic_tls_zeroize_state(state)
            return {"ok":false,"error":NET_EUNSUP,"stage":"version_negotiation","packet":packet}
         }
         if int(header.get("version",0))!=1 { packet_index+=1 continue }
         if int(header.get("packet_type",-1))==3 {
            if packet_index!=0||initial_done||retry_seen||header.get("dcid",[])!=source_cid { packet_index+=1 continue }
            def accepted_retry=quic_tls_accept_retry(state,packet)
            if !accepted_retry.get("ok",false) { packet_index+=1 continue }
            state=accepted_retry.get("state",state)
            retry_seen=true
            next_initial_pn=0
            rto=250
            retry_received=true
            break
         }
         mut accepted={"ok":false,"error":NET_EAGAIN,"state":state}
         if !initial_done&&int(header.get("packet_type",-1))==0 {
            accepted=quic_tls_accept_server_initial(state,packet)
         } elif initial_done&&int(header.get("packet_type",-1))==2 {
            accepted=quic_tls_accept_handshake_packet(state,packet,roots,host,crls)
         } else { packet_index+=1 continue }
         state=accepted.get("state",state)
         if int(header.get("packet_type",-1))==0&&
         int(state.get("server_initial_packet_number",-1))>=0&&
         int(state.get("server_initial_packet_number",-1))!=last_server_initial_acked&&
         (accepted.get("ok",false)||int(accepted.get("error",NET_EAGAIN))==NET_EAGAIN) {
            def ack_packet=_quic_tls_initial_ack_packet(state,
               int(state.get("server_initial_packet_number",-1)),next_initial_pn)
            if !ack_packet.get("ok",false)||udp_sendto(fd,ip,port,bytes_to_str(ack_packet.get("packet",[])))!=
            ack_packet.get("packet",[]).len {
               state=_quic_tls_zeroize_state(state)
               return {"ok":false,"error":NET_EPROTO,"stage":"send_initial_ack","sent":sends}
            }
            last_server_initial_acked=int(state.get("server_initial_packet_number",-1))
            next_initial_pn+=1
         }
         if int(header.get("packet_type",-1))==2&&
         to_str(state.get("stage",""))!="connected"&&
         int(state.get("server_handshake_packet_number",-1))>=0&&
         int(state.get("server_handshake_packet_number",-1))!=last_server_handshake_acked&&
         (accepted.get("ok",false)||int(accepted.get("error",NET_EAGAIN))==NET_EAGAIN) {
            def ack_packet=_quic_tls_handshake_ack_packet(state,
               int(state.get("server_handshake_packet_number",-1)),client_handshake_pn)
            if !ack_packet.get("ok",false)||udp_sendto(fd,ip,port,bytes_to_str(ack_packet.get("packet",[])))!=
            ack_packet.get("packet",[]).len {
               state=_quic_tls_zeroize_state(state)
               return {"ok":false,"error":NET_EPROTO,"stage":"send_handshake_ack","sent":sends}
            }
            last_server_handshake_acked=int(state.get("server_handshake_packet_number",-1))
            client_handshake_pn+=1
            state["client_handshake_packet_number"]=client_handshake_pn
         }
         if accepted.get("ok",false) {
            if to_str(state.get("stage",""))!="wait_server_hello" {
               initial_done=true
               rto=1000
            }
         } elif int(accepted.get("error",NET_EAGAIN))!=NET_EAGAIN {
            def tls_stage=to_str(state.get("stage",""))
            def cause_stage=to_str(accepted.get("stage",""))
            def message_type=int(accepted.get("message_type",-1))
            def packet_number=int(accepted.get("packet_number",-1))
            def packet_header=accepted.get("packet_header",[])
            def cipher_suite=int(state.get("suite",0))
            state=_quic_tls_zeroize_state(state)
            return {"ok":false,"error":accepted.get("error",NET_EPROTO),"stage":"handshake",
               "tls_stage":accepted.get("tls_stage",tls_stage),"cause_stage":cause_stage,
               "message_type":message_type,"packet_number":packet_number,
               "packet_header":packet_header,"suite":cipher_suite,
               "wire_dcid":accepted.get("wire_dcid",[]),
               "expected_dcid":accepted.get("expected_dcid",[]),
               "key_dcid":accepted.get("key_dcid",[]),
               "frame_type":accepted.get("frame_type",-1),
               "close_code":accepted.get("close_code",-1),
               "close_frame_type":accepted.get("close_frame_type",-1),
               "close_reason":accepted.get("close_reason",""),
               "certificate":accepted.get("certificate",dict()),
               "certificate_stage":accepted.get("certificate_stage",""),
               "certificate_error":accepted.get("certificate_error",dict()),
               "certificate_index":accepted.get("certificate_index",-1),
               "certificate_parse_error":accepted.get("certificate_parse_error",dict()),
               "transport_parameters":accepted.get("transport_parameters",dict())}
         }
         if to_str(state.get("stage",""))=="connected" {
            def finished_packet=accepted.get("client_finished_packet",[])
            if finished_packet.len==0||udp_sendto(fd,ip,port,bytes_to_str(finished_packet))!=finished_packet.len {
               state=_quic_tls_zeroize_state(state)
               return {"ok":false,"error":NET_EPROTO,"stage":"send_client_finished","state":state}
            }
            return {"ok":true,"error":NET_OK,"stage":"connected","state":state,
               "alpn":state.get("alpn",""),"application_keys":state.get("application_keys",dict()),
               "retry_seen":retry_seen,"sent":sends}
         }
         packet_index+=1
      }
      if retry_received { continue }
   }
   state=_quic_tls_zeroize_state(state)
   {"ok":false,"error":NET_EAGAIN,"stage":"timeout","state":state,"sent":sends,
      "retry_seen":retry_seen}
}

fn quic_unprotect_initial(list destination_cid,list packet,bool server=false) dict {
   "Authenticate and remove QUIC v1 Initial AEAD/header protection for a single packet."
   if packet.len<7||packet.len>QUIC_MAX_PACKET { return {"ok":false,"error":NET_EPROTO} }
   def keys=quic_initial_keys(destination_cid,server)
   if !keys.get("ok",false) { return keys }
   def first=int(packet[0])&255
   if (first&128)==0||(first&64)==0 { return {"ok":false,"error":NET_EPROTO} }
   if packet[1]!=0||packet[2]!=0||packet[3]!=0||packet[4]!=1||((first>>4)&3)!=0 { return {"ok":false,"error":NET_EPROTO} }
   mut p=5
   def dl=int(packet[p])&255
   p+=1
   if dl>20||p+dl+1>packet.len { return {"ok":false,"error":NET_EPROTO} }
   p+=dl
   def sl=int(packet[p])&255
   p+=1
   if sl>20||p+sl>packet.len { return {"ok":false,"error":NET_EPROTO} }
   p+=sl
   def token_len=_q_read_var(packet,p)
   if !token_len.get("ok",false) { return token_len }
   p=int(token_len["next"])
   if int(token_len["value"])>packet.len-p { return {"ok":false,"error":NET_EPROTO} }
   p+=int(token_len["value"])
   def encoded_len=_q_read_var(packet,p)
   if !encoded_len.get("ok",false) { return encoded_len }
   p=int(encoded_len["next"])
   def pn_offset=p
   def sample_offset=pn_offset+4
   if sample_offset+16>packet.len||p+int(encoded_len["value"])!=packet.len { return {"ok":false,"error":NET_EPROTO} }
   mut sample=list(16)
   __list_set_len(sample,16)
   mut i=0
   while i<16 {
      sample[i]=packet[sample_offset+i]
      i+=1
   }
   def mask=aes_encrypt_block(aes_init(keys["hp"]),sample)
   if !is_list(mask)||mask.len<5 { return {"ok":false,"error":NET_EPROTO} }
   def unmasked_first=(first^(int(mask[0])&15))&255
   ;; RFC 9001 §17.2.1: reserved bits are protected but MUST decode to zero.
   if (unmasked_first&12)!=0 { return {"ok":false,"error":NET_EPROTO} }
   def pn_len=(unmasked_first&3)+1
   if p+pn_len>packet.len { return {"ok":false,"error":NET_EPROTO} }
   mut header=list(p+pn_len)
   __list_set_len(header,p+pn_len)
   i=0
   while i<p {
      header[i]=packet[i]
      i+=1
   }
   header[0]=unmasked_first
   mut pn=0
   i=0
   while i<pn_len {
      def b=(int(packet[p+i])&255)^(int(mask[i+1])&255)
      header[p+i]=b
      pn=pn*256+b
      i+=1
   }
   def ciphertext_len=int(encoded_len["value"])-pn_len
   if ciphertext_len<16 { return {"ok":false,"error":NET_EPROTO} }
   mut ct=list(ciphertext_len-16)
   mut tag=list(16)
   __list_set_len(ct,ciphertext_len-16)
   __list_set_len(tag,16)
   i=0
   while i<ct.len {
      ct[i]=packet[p+pn_len+i]
      i+=1
   }
   i=0
   while i<16 {
      tag[i]=packet[p+pn_len+ct.len+i]
      i+=1
   }
   def plain=gcm_decrypt(keys["key"],_q_nonce(keys["iv"],pn),header,ct,tag)
   if !is_list(plain) { return {"ok":false,"error":NET_EPROTO} }
   {"ok":true,"packet_number":pn,"plaintext":plain,"header":header}
}

fn quic_protect_packet(list key,list iv,list hp,list header,int packet_number,
   int packet_number_length,list plaintext,bool long_header=true,
   int suite=4865) dict {
   "Protect a QUIC packet payload and header with a traffic key and header-protection key. `header` ends before the packet number."
   def key_len=suite==4865?16:32
   if (suite!=4865&&suite!=4866&&suite!=4867)||key.len!=key_len||iv.len!=12||hp.len!=key_len||header.len<1||packet_number_length<1||packet_number_length>4||
   packet_number<0||packet_number>QUIC_MAX_VARINT||plaintext.len>QUIC_MAX_PACKET-64 { return {"ok":false,"error":NET_EINVAL} }
   mut aad=net_cat(header,_q_pn_bytes(packet_number,packet_number_length))
   aad[0]=(int(aad[0])&252)|(packet_number_length-1)
   def sealed=_q_seal(suite,key,_q_nonce(iv,packet_number),aad,plaintext)
   if !is_list(sealed)||sealed.len!=2 { return {"ok":false,"error":NET_EPROTO} }
   mut packet=net_cat(aad,net_cat(sealed[0],sealed[1]))
   def pn_offset=header.len
   def sample_offset=pn_offset+4
   if sample_offset+16>packet.len { return {"ok":false,"error":NET_EPROTO} }
   mut sample=list(16)
   __list_set_len(sample,16)
   mut i=0
   while i<16 {
      sample[i]=packet[sample_offset+i]
      i+=1
   }
   def mask=_q_hp_mask(suite,hp,sample)
   if !is_list(mask)||mask.len<5 { return {"ok":false,"error":NET_EPROTO} }
   packet[0]=(int(packet[0])&255)^(int(mask[0])&(long_header?15:31))
   i=0
   while i<packet_number_length {
      packet[pn_offset+i]=(int(packet[pn_offset+i])&255)^(int(mask[i+1])&255)
      i+=1
   }
   {"ok":true,"packet":packet,"pn_offset":pn_offset}
}

fn quic_unprotect_packet(list key,list iv,list hp,list packet,int pn_offset,bool long_header=true,
   int suite=4865,int largest_received=-1) dict {
   "Authenticate and unprotect a QUIC packet with a known packet-number offset."
   def key_len=suite==4865?16:32
   def min_offset=long_header?7:1
   if (suite!=4865&&suite!=4866&&suite!=4867)||key.len!=key_len||iv.len!=12||hp.len!=key_len||
   pn_offset<min_offset||packet.len>QUIC_MAX_PACKET||pn_offset+4+16>packet.len||
   largest_received< -1||largest_received>=QUIC_MAX_VARINT { return {"ok":false,"error":NET_EINVAL} }
   mut sample=list(16)
   __list_set_len(sample,16)
   mut i=0
   while i<16 {
      sample[i]=packet[pn_offset+4+i]
      i+=1
   }
   def mask=_q_hp_mask(suite,hp,sample)
   if !is_list(mask)||mask.len<5 { return {"ok":false,"error":NET_EPROTO} }
   def first=(int(packet[0])&255)^(int(mask[0])&(long_header?15:31))
   ;; Header-form, fixed and reserved bits(RFC 9000 §17.2, RFC 9001 §17.2/17.3).
   if long_header {
      if (first&128)==0||(first&64)==0||(first&12)!=0 { return {"ok":false,"error":NET_EPROTO} }
   } else {
      if (first&128)!=0||(first&64)==0||(first&24)!=0 { return {"ok":false,"error":NET_EPROTO} }
   }
   def pn_len=(first&3)+1
   if pn_offset+pn_len>packet.len { return {"ok":false,"error":NET_EPROTO} }
   mut aad=list(pn_offset+pn_len)
   __list_set_len(aad,pn_offset+pn_len)
   i=0
   while i<pn_offset {
      aad[i]=packet[i]
      i+=1
   }
   aad[0]=first
   mut truncated=0
   i=0
   while i<pn_len {
      def b=(int(packet[pn_offset+i])&255)^(int(mask[i+1])&255)
      aad[pn_offset+i]=b
      truncated=truncated*256+b
      i+=1
   }
   def pn=_q_decode_packet_number(truncated,pn_len,largest_received)
   if pn<0 { return {"ok":false,"error":NET_EPROTO,"header":aad,"pn":truncated} }
   def ct_len=packet.len-aad.len-16
   if ct_len<0 { return {"ok":false,"error":NET_EPROTO} }
   mut ct=list(ct_len)
   mut tag=list(16)
   __list_set_len(ct,ct_len)
   __list_set_len(tag,16)
   i=0
   while i<ct_len {
      ct[i]=packet[aad.len+i]
      i+=1
   }
   i=0
   while i<16 {
      tag[i]=packet[aad.len+ct_len+i]
      i+=1
   }
   def plain=_q_open(suite,key,_q_nonce(iv,pn),aad,ct,tag)
   if !is_list(plain) { return {"ok":false,"error":NET_EPROTO,"header":aad,"pn":pn} }
   {"ok":true,"first_byte":first,"packet_number":pn,"truncated_packet_number":truncated,
      "plaintext":plain,"header":aad}
}

fn quic_ack_encode(int largest,int delay,int first_range,list ranges=[]) list<int> {
   "Encode an ACK frame with gap/range pairs following the first range(RFC 9000 §19.3)."
   if largest<0||largest>QUIC_MAX_VARINT||delay<0||delay>QUIC_MAX_VARINT||first_range<0||first_range>largest||ranges.len>256 { return [] }
   mut out=[2]
   out=net_cat(out,_q_var_bytes(largest))
   out=net_cat(out,_q_var_bytes(delay))
   out=net_cat(out,_q_var_bytes(ranges.len))
   out=net_cat(out,_q_var_bytes(first_range))
   mut i=0
   while i<ranges.len {
      def gap=int(ranges[i].get("gap",0))
      def range=int(ranges[i].get("range",0))
      if gap<0||range<0||gap>QUIC_MAX_VARINT||range>QUIC_MAX_VARINT { return [] }
      out=net_cat(out,_q_var_bytes(gap))
      out=net_cat(out,_q_var_bytes(range))
      i+=1
   }
   out
}

fn quic_ack_parse(list frame) dict {
   if frame.len<1||frame[0]!=2 { return {"ok":false,"error":NET_EPROTO} }
   mut p=1
   def largest=_q_read_var(frame,p)
   if !largest.get("ok",false) { return largest }
   p=int(largest["next"])
   def delay=_q_read_var(frame,p)
   if !delay.get("ok",false) { return delay }
   p=int(delay["next"])
   def count=_q_read_var(frame,p)
   if !count.get("ok",false)||int(count.get("value",0))>256 { return {"ok":false,"error":NET_EPROTO} }
   p=int(count["next"])
   def first=_q_read_var(frame,p)
   if !first.get("ok",false)||int(first.get("value",0))>int(largest["value"]) { return {"ok":false,"error":NET_EPROTO} }
   p=int(first["next"])
   mut list<dict> ranges=[]
   mut i=0
   while i<int(count["value"]) {
      def gap=_q_read_var(frame,p)
      if !gap.get("ok",false) { return gap }
      p=int(gap["next"])
      def range=_q_read_var(frame,p)
      if !range.get("ok",false) { return range }
      p=int(range["next"])
      ranges=ranges.append({"gap":gap["value"],"range":range["value"]})
      i+=1
   }
   if p!=frame.len { return {"ok":false,"error":NET_EPROTO} }
   {"ok":true,"largest":largest["value"],"delay":delay["value"],"first_range":first["value"],"ranges":ranges}
}

fn quic_recovery_new(int pto_ms=1000) dict {
   if pto_ms<1 { pto_ms=1000 }
   {"sent":dict(),"streams":dict(),"pto_ms":pto_ms,"largest_acked":-1}
}

fn quic_recovery_track(dict recovery,int pn,list payload,int sent_at) dict {
   if pn<0||pn>QUIC_MAX_VARINT||sent_at<0 { return {"ok":false,"error":NET_EINVAL,"recovery":recovery} }
   def dict sent=recovery.get("sent",dict())
   def key=to_str(pn)
   if is_dict(sent.get(key,0)) { return {"ok":false,"error":NET_EPROTO,"recovery":recovery} }
   sent[key]={"pn":pn,"payload":payload,"sent_at":sent_at,"acked":false,"losses":0}
   recovery["sent"]=sent
   {"ok":true,"recovery":recovery}
}

fn quic_recovery_ack(dict recovery,list acked_packet_numbers,int ack_delay_ms=0) dict {
   if acked_packet_numbers.len==0||acked_packet_numbers.len>4096||ack_delay_ms<0 { return {"ok":false,"error":NET_EINVAL,"recovery":recovery} }
   def dict sent=recovery.get("sent",dict())
   mut dict retained=dict()
   mut list<int> acked=[]
   mut largest_acked=-1
   def keys=sent.keys()
   mut i=0
   while i<keys.len {
      def key=to_str(keys[i])
      def packet=sent.get(key,dict())
      def pn=int(packet.get("pn",-1))
      mut matched=false
      mut j=0
      while j<acked_packet_numbers.len {
         if int(acked_packet_numbers[j])==pn { matched=true }
         j+=1
      }
      if matched {
         acked=acked.append(pn)
         if pn>largest_acked { largest_acked=pn }
      } else { retained[key]=packet }
      i+=1
   }
   if largest_acked<0 { return {"ok":false,"error":NET_EPROTO,"recovery":recovery} }
   recovery["sent"]=retained
   recovery["largest_acked"]=largest_acked
   recovery["last_ack_delay_ms"]=ack_delay_ms
   {"ok":true,"acked":acked,"recovery":recovery}
}

fn quic_recovery_expired(dict recovery,int now_ms) dict {
   "Return packets older than PTO for retransmission and update their loss count."
   if now_ms<0 { return {"ok":false,"error":NET_EINVAL,"recovery":recovery} }
   def dict sent=recovery.get("sent",dict())
   def pto=int(recovery.get("pto_ms",1000))
   mut dict keep=dict()
   mut list<int> expired=[]
   def keys=sent.keys()
   mut i=0
   while i<keys.len {
      def key=to_str(keys[i])
      mut packet=sent.get(key,dict())
      def deadline=int(packet.get("sent_at",0))+pto
      if now_ms>=deadline {
         packet["losses"]=int(packet.get("losses",0))+1
         expired=expired.append(int(packet.get("pn",-1)))
      } else { keep[key]=packet }
      i+=1
   }
   recovery["sent"]=keep
   {"ok":true,"expired":expired,"recovery":recovery}
}

def QUIC_DEFAULT_MAX_STREAM_DATA=262144
def QUIC_DEFAULT_MAX_DATA=1048576
def QUIC_MAX_TRACKED_STREAMS=64

fn quic_stream_store(dict connection,int stream_id,list bytes) dict {
   "Buffer in-order STREAM data under the connection receive window.
   Callers deliver stream bytes in order ; the per-stream and per-connection
   windows bound reassembly until MAX_DATA/MAX_STREAM_DATA updates arrive."
   if stream_id<0||stream_id>QUIC_MAX_VARINT||!is_list(bytes)||bytes.len>QUIC_MAX_PACKET*16 {
      return {"ok":false,"error":NET_EINVAL,"connection":connection}
   }
   def dict streams=connection.get("streams",dict())
   def key=to_str(stream_id)
   if !streams.has(key)&&streams.len>=int(connection.get("max_streams",QUIC_MAX_TRACKED_STREAMS)) {
      return {"ok":false,"error":NET_EOVERFLOW,"connection":connection}
   }
   def raw=streams.get(key,[])
   def current=is_list(raw)?raw:[]
   def stream_limit=int(connection.get("max_stream_data",QUIC_DEFAULT_MAX_STREAM_DATA))
   def total_limit=int(connection.get("max_data",QUIC_DEFAULT_MAX_DATA))
   if stream_limit<0||total_limit<0 { return {"ok":false,"error":NET_EINVAL,"connection":connection} }
   def total=int(connection.get("stream_total",0))
   if current.len+bytes.len>stream_limit||total+bytes.len>total_limit {
      return {"ok":false,"error":NET_EOVERFLOW,"connection":connection}
   }
   streams=streams.set(key,net_cat(current,bytes))
   connection["streams"]=streams
   connection["stream_total"]=total+bytes.len
   {"ok":true,"connection":connection,"stream_bytes":current.len+bytes.len,"total_bytes":total+bytes.len}
}

fn quic_stream_read(dict connection,int stream_id,int max_bytes=65536) dict {
   if stream_id<0||max_bytes<0 { return {"ok":false,"error":NET_EINVAL} }
   def dict streams=connection.get("streams",dict())
   def raw=streams.get(to_str(stream_id),[])
   def current=is_list(raw)?raw:[]
   def n=current.len<max_bytes?current.len:max_bytes
   mut list<int> out=list(n)
   mut list<int> remain=list(current.len-n)
   __list_set_len(out,n)
   __list_set_len(remain,current.len-n)
   mut i=0
   while i<n {
      out[i]=current[i]
      i+=1
   }
   while i<current.len {
      remain[i-n]=current[i]
      i+=1
   }
   connection["streams"]=streams.set(to_str(stream_id),remain)
   mut buffered=int(connection.get("stream_total",0))-n
   if buffered<0 { buffered=0 }
   connection["stream_total"]=buffered
   {"ok":true,"data":out,"connection":connection,"eof":current.len==0,"total_bytes":buffered}
}

fn _q_u8(int v) str { bytes_to_str([v&255]) }

fn _q_be(any data,int pos,int n) int {
   mut v=0
   mut i=0
   while i<n { v=v*256+(load8(data,pos+i)&255) i+=1 }
   v
}

fn quic_varint_decode_bytes(list data,int pos=0) dict {
   if pos<0||pos>=data.len { return {"ok":false,"error":NET_EPROTO} }
   def first=int(data[pos])&255
   def size=1 << (first >> 6)
   if pos+size>data.len { return {"ok":false,"error":NET_EAGAIN,"needed":pos+size} }
   mut value=first&63
   mut i=1
   while i<size { value=value*256+(int(data[pos+i])&255) i+=1 }
   ;; RFC 9000 permits a value to use a longer encoding than necessary.
   ;; Do not reject these on receive; senders should prefer the shortest form.
   {"ok":true,"error":NET_OK,"value":value,"size":size,"next":pos+size}
}

fn quic_varint_decode(str data,int pos=0) dict {
   if pos<0||pos>=data.len { return {"ok":false,"error":NET_EPROTO} }
   mut raw=list(data.len)
   __list_set_len(raw,data.len)
   mut i=0
   while i<data.len { raw[i]=load8(data,i)&255 i+=1 }
   quic_varint_decode_bytes(raw,pos)
}

fn quic_varint_encode_bytes(int value) list<int> {
   if value<0||value>QUIC_MAX_VARINT { return [] }
   net_quic_varint(value)
}

fn quic_varint_encode(int value) str {
   bytes_to_str(quic_varint_encode_bytes(value))
}

fn quic_parse_header(str packet) dict {
   "Parse the QUIC invariant header prefix without decrypting protected packet fields."
   if packet.len<1||packet.len>QUIC_MAX_PACKET { return {"ok":false,"error":NET_EPROTO} }
   def first=load8(packet,0)&255
   if (first&128)==0 { return {"ok":false,"error":NET_EUNSUP,"kind":"short","first_byte":first} }
   if (first&64)==0 { return {"ok":false,"error":NET_EPROTO} }
   if packet.len<6 { return {"ok":false,"error":NET_EPROTO} }
   def version=_q_be(packet,1,4)
   mut p=5
   def dl=load8(packet,p)&255
   p+=1
   if dl>20||p+dl+1>packet.len { return {"ok":false,"error":NET_EPROTO} }
   def dcid=_substr(packet,p,p+dl)
   p+=dl
   def sl=load8(packet,p)&255
   p+=1
   if sl>20||p+sl>packet.len { return {"ok":false,"error":NET_EPROTO} }
   def scid=_substr(packet,p,p+sl)
   p+=sl
   {"ok":true,"error":NET_OK,"long_header":true,"first_byte":first,"version":version,
      "version_negotiation":version==0,"packet_type":(first>>4)&3,"dcid":dcid,"scid":scid,"payload_offset":p}
}

fn h3_parse_frame(str stream,int pos=0,int max_frame=16777216) dict {
   def typ=quic_varint_decode(stream,pos)
   if !typ.get("ok",false) { return typ }
   def len=quic_varint_decode(stream,int(typ.get("next",0)))
   if !len.get("ok",false) { return len }
   def size=int(len.get("value",0))
   def start=int(len.get("next",0))
   if size<0||size>max_frame { return {"ok":false,"error":NET_EOVERFLOW} }
   if start+size>stream.len { return {"ok":false,"error":NET_EAGAIN,"needed":start+size} }
   {"ok":true,"error":NET_OK,"type":typ.get("value",0),"length":size,
      "payload":_substr(stream,start,start+size),"consumed":start+size,"remainder":_substr(stream,start+size,stream.len)}
}

fn h3_encode_frame(int typ,str payload) str {
   def t=quic_varint_encode(typ)
   def n=quic_varint_encode(payload.len)
   if t.len==0||n.len==0||payload.len>16777216 { return "" }
   t+n+payload
}

#main {
   def one=quic_varint_decode(quic_varint_encode(63))
   def two=quic_varint_decode(quic_varint_encode(16384))
   assert(one.get("ok",false)&&int(one.get("value",0))==63,"QUIC one-byte varint")
   assert(two.get("ok",false)&&int(two.get("value",0))==16384,"QUIC four-byte varint")
   assert(!quic_varint_decode(_q_u8(64)+_q_u8(1)).get("ok",false),"reject nonminimal varint")
   def frame=h3_parse_frame(h3_encode_frame(1,"headers"))
   assert(frame.get("ok",false)&&to_str(frame.get("payload",""))=="headers","HTTP/3 frame codec")
   def cid="8394c8f03e515708".unhex
   def initial=quic_initial_keys(cid)
   assert(initial.get("ok",false),"QUIC v1 client Initial keys derive")
   assert(bytes_to_hex(initial["secret"])=="c00cf151ca5be075ed0ebfb5c80323c42d6b7db67881289af4008f1f6c357aea","RFC 9001 client Initial secret")
   assert(bytes_to_hex(initial["key"])=="1f369613dd76d5467730efcbe3b1a22d","RFC 9001 client Initial key")
   assert(bytes_to_hex(initial["iv"])=="fa044b2f42a3fd3b46fb255c","RFC 9001 client Initial IV")
   def prot=quic_protect_initial(cid,[1,2,3],7,[1,2,3,4,5,6,7,8,9,10])
   def unprot=quic_unprotect_initial(cid,prot["packet"])
   assert(prot.get("ok",false)&&unprot.get("ok",false)&&unprot["packet_number"]==7&&unprot["plaintext"]==[1,2,3,4,5,6,7,8,9,10],"QUIC Initial protected packet roundtrip")
   def traffic_key=initial["key"]
   def traffic_iv=initial["iv"]
   def traffic_hp=initial["hp"]
   def short_header=[64,1,2,3]
   def short_packet=quic_protect_packet(traffic_key,traffic_iv,traffic_hp,short_header,257,2,[10,20,30,40,50,60],false)
   def short_plain=quic_unprotect_packet(traffic_key,traffic_iv,traffic_hp,short_packet["packet"],4,false)
   assert(short_packet.get("ok",false)&&short_plain.get("ok",false)&&short_plain["packet_number"]==257&&short_plain["plaintext"]==[10,20,30,40,50,60],"QUIC short-header protected packet roundtrip")
   def ack=quic_ack_encode(10,0,2,[{"gap":1,"range":1}])
   def ack_info=quic_ack_parse(ack)
   assert(ack_info.get("ok",false)&&ack_info["largest"]==10&&ack_info["ranges"].len==1,"QUIC ACK frame codec")
   mut recovery=quic_recovery_new(10)
   recovery=quic_recovery_track(recovery,1,[1],0)["recovery"]
   recovery=quic_recovery_track(recovery,2,[2],0)["recovery"]
   def expired=quic_recovery_expired(recovery,10)
   assert(expired.get("ok",false)&&expired["expired"].len==2,"QUIC PTO expiration")
   mut conn=quic_recovery_new()
   conn=quic_stream_store(conn,0,[1,2,3])["connection"]
   def stream=quic_stream_read(conn,0,2)
   assert(stream.get("ok",false)&&stream["data"]==[1,2]&&stream["connection"]["streams"].get("0",[])==[3],"QUIC stream buffer drain")
   print("✓ core.os.net.quic codec self-test passed")
}
