;; Keywords: net ssh rfc4253 identification packet framing
;; SSH-2 identification, Curve25519 key exchange and AES-GCM transport helpers.
;; References:
;; - core.os.net
;; - RFC 4253
module core.os.net.ssh(ssh_parse_identification, ssh_parse_packet, ssh_parse_kexinit,
   ssh_mpint, ssh_curve25519_shared, ssh_curve25519_exchange_hash, ssh_kdf_sha256,
   ssh_gcm_encrypt_packet, ssh_gcm_decrypt_packet, ssh_ed25519_fingerprint,
   ssh_verify_ed25519_host_signature, ssh_verify_ed25519_host_pin,
   ssh_handshake, ssh_connect, ssh_send, ssh_receive, ssh_close,
   ssh_channel_open_session, ssh_channel_request, ssh_channel_write,
   ssh_channel_read, ssh_channel_close)
use core
use core.str (_substr)
use core.os.net.bytes (net_u32_list)
use core.str (startswith, split, find)
use core.math.hash (sha256_bytes)
use core.math.bin (bytes_to_str, bytes_to_base64, bytes_to_hex)
use core.math.cipher.block.mode.gcm (gcm_encrypt, gcm_decrypt)
use core.math.cipher.symmetric.aes (v_zeroize)
use core.math.public_key.ecc.montgomery (x25519_scalarmult, x25519_public_key)
use core.math.public_key.ecc.edwards (ed25519_verify)
use core.os.net.tls13 (tls13_random_bytes)
use core.os.net.socket (socket_connect, socket_set_timeout_ms, read_socket_exact, read_socket_until, write_socket_all, close_socket)
use core.os.net.err (NET_OK, NET_EPROTO, NET_EOVERFLOW)

def SSH_MAX_PACKET=1048576

fn _ssh_sub(str data,int start,int end) str {
   if start<0||end>data.len||start>end { return "" }
   mut raw=[]
   mut i=start
   while i<end { raw=raw.append(load8(data,i)&255) i+=1 }
   bytes_to_str(raw)
}

fn _ssh_reverse(list value) list<int> {
   mut out=[]
   mut i=value.len-1
   while i>=0 { out=out.append(int(value.get(i,0))&255) i-=1 }
   out
}

fn _ssh_add(list left,list right) list<int> {
   mut out=left
   mut i=0
   while i<right.len { out=out.append(int(right.get(i,0))&255) i+=1 }
   out
}

fn _ssh_wire_string(str value) list<int> {
   mut out=net_u32_list(value.len)
   mut i=0
   while i<value.len { out=out.append(load8(value,i)&255) i+=1 }
   out
}

fn ssh_mpint(list little_endian) list<int> {
   mut end=little_endian.len-1
   while end>=0&&int(little_endian.get(end,0))==0 { end-=1 }
   if end<0 { return [0,0,0,0] }
   def sign=(int(little_endian.get(end,0))&128)!=0
   def n=end+1+(sign?1:0)
   mut out=net_u32_list(n)
   if sign { out=out.append(0) }
   mut i=end
   while i>=0 { out=out.append(int(little_endian.get(i,0))&255) i-=1 }
   out
}

fn _ssh_kex_mpint(list shared) list<int> {
   def reversed=_ssh_reverse(shared)
   def encoded=ssh_mpint(reversed)
   _=v_zeroize(reversed)
   encoded
}

fn ssh_curve25519_shared(list private_key,list peer_public) list<int> {
   if private_key.len!=32||peer_public.len!=32 { return [] }
   def shared=x25519_scalarmult(private_key,peer_public)
   if shared.len!=32 { return [] }
   mut nonzero=false
   mut i=0
   while i<shared.len { if int(shared.get(i,0))!=0 { nonzero=true } i+=1 }
   if !nonzero { return [] }
   shared
}

fn _ssh_read_string(str data,int pos,int end) dict {
   if pos<0||pos+4>end { return {"ok":false} }
   def n=((load8(data,pos)&255)<<24)|((load8(data,pos+1)&255)<<16)|((load8(data,pos+2)&255)<<8)|(load8(data,pos+3)&255)
   if n<0||n>65535||pos+4+n>end { return {"ok":false} }
   {"ok":true,"value":_ssh_sub(data,pos+4,pos+4+n),"next":pos+4+n}
}

fn _ssh_name_list(str value) list<str> {
   if value.len==0 { return [] }
   split(value,",")
}

fn ssh_parse_kexinit(str payload) dict {
   if payload.len<17||payload.len>65535||load8(payload,0)!=20 { return {"ok":false,"error":NET_EPROTO} }
   mut p=17
   mut names=[]
   mut i=0
   while i<10 {
      def row=_ssh_read_string(payload,p,payload.len)
      if !row.get("ok",false) { return {"ok":false,"error":NET_EPROTO} }
      def value=to_str(row.get("value",""))
      if value.len>0 {
         if load8(value,0)==44||load8(value,value.len-1)==44||find(value,",,")>=0 { return {"ok":false,"error":NET_EPROTO} }
      }
      names=names.append(_ssh_name_list(value))
      p=int(row.get("next",p))
      i+=1
   }
   if p+5!=payload.len { return {"ok":false,"error":NET_EPROTO} }
   def follows=load8(payload,p)&255
   if follows>1 { return {"ok":false,"error":NET_EPROTO} }
   if load8(payload,p+1)!=0||load8(payload,p+2)!=0||load8(payload,p+3)!=0||load8(payload,p+4)!=0 { return {"ok":false,"error":NET_EPROTO} }
   {"ok":true,"error":NET_OK,"cookie":_ssh_sub(payload,1,17),"kex":names.get(0,[]),
      "host_key":names.get(1,[]),"cipher_c2s":names.get(2,[]),"cipher_s2c":names.get(3,[]),
      "mac_c2s":names.get(4,[]),"mac_s2c":names.get(5,[]),"compression_c2s":names.get(6,[]),
      "compression_s2c":names.get(7,[]),"language_c2s":names.get(8,[]),"language_s2c":names.get(9,[]),
      "first_kex_packet_follows":follows==1,"reserved":0}
}

fn ssh_curve25519_exchange_hash(str client_version,str server_version,list client_kexinit,
   list server_kexinit,str server_host_key,list client_ephemeral,list server_ephemeral,list shared_secret) list<int> {
   if client_version.len>255||server_version.len>255||client_kexinit.len>65535||server_kexinit.len>65535||
   server_host_key.len==0||client_ephemeral.len!=32||server_ephemeral.len!=32||shared_secret.len!=32 { return [] }
   ;; X25519 wire output is a little-endian octet string. RFC 8731 encodes
   ;; those octets as an unsigned big-endian SSH mpint.
   def k=_ssh_kex_mpint(shared_secret)
   mut transcript=[]
   transcript=_ssh_add(transcript,_ssh_wire_string(client_version))
   transcript=_ssh_add(transcript,_ssh_wire_string(server_version))
   transcript=_ssh_add(transcript,net_u32_list(client_kexinit.len))
   transcript=_ssh_add(transcript,client_kexinit)
   transcript=_ssh_add(transcript,net_u32_list(server_kexinit.len))
   transcript=_ssh_add(transcript,server_kexinit)
   transcript=_ssh_add(transcript,_ssh_wire_string(server_host_key))
   transcript=_ssh_add(transcript,net_u32_list(client_ephemeral.len))
   transcript=_ssh_add(transcript,client_ephemeral)
   transcript=_ssh_add(transcript,net_u32_list(server_ephemeral.len))
   transcript=_ssh_add(transcript,server_ephemeral)
   transcript=_ssh_add(transcript,k)
   def digest=sha256_bytes(transcript)
   _=v_zeroize(k)
   _=v_zeroize(transcript)
   digest
}

fn ssh_kdf_sha256(list k_mpint,list exchange_hash,list session_id,int letter,int out_len) list<int> {
   if exchange_hash.len!=32||session_id.len!=32||letter<65||letter>70||out_len<1||out_len>4096 { return [] }
   mut out=[]
   mut first=true
   while out.len<out_len {
      mut input=[]
      input=_ssh_add(input,k_mpint)
      input=_ssh_add(input,exchange_hash)
      if first { input=input.append(letter) input=_ssh_add(input,session_id) }
      else { input=_ssh_add(input,out) }
      def block=sha256_bytes(input)
      out=_ssh_add(out,block)
      _=v_zeroize(input)
      _=v_zeroize(block)
      first=false
   }
   mut trimmed=[]
   mut i=0
   while i<out_len { trimmed=trimmed.append(int(out.get(i,0))&255) i+=1 }
   _=v_zeroize(out)
   trimmed
}

fn _ssh_nonce(list iv,int sequence) list<int> {
   if iv.len!=12||sequence<0||sequence>=4294967295 { return [] }
   ;; RFC 5647 uses the derived IV for the first operation and advances its
   ;; eight-byte invocation field once per later operation. SSH packet
   ;; sequence numbers are tracked separately from this AEAD counter.
   mut nonce=[]
   mut i=0
   while i<4 { nonce=nonce.append(int(iv.get(i,0))&255) i+=1 }
   mut carry=sequence
   mut tail=[]
   i=11
   while i>=4 {
      def addend=carry&255
      def sum=(int(iv.get(i,0))&255)+addend
      tail=tail.append(sum&255)
      carry=(carry>>8)+(sum>>8)
      i-=1
   }
   if carry!=0 { return [] }
   def ordered=_ssh_reverse(tail)
   _ssh_add(nonce,ordered)
}

fn ssh_gcm_encrypt_packet(list key,list iv,int sequence,list payload) list<int> {
   if (key.len!=16&&key.len!=32)||iv.len!=12||sequence<0||payload.len>1048000 { return [] }
   mut padding=16-((payload.len+1)%16)
   if padding<4 { padding+=16 }
   def packet_length=payload.len+1+padding
   if packet_length>SSH_MAX_PACKET { return [] }
   mut random=tls13_random_bytes(padding)
   if random.len!=padding { return [] }
   mut plaintext=[padding]
   mut i=0
   while i<payload.len { plaintext=plaintext.append(int(payload.get(i,0))&255) i+=1 }
   i=0
   while i<random.len { plaintext=plaintext.append(int(random.get(i,0))&255) i+=1 }
   random=[]
   def aad=net_u32_list(packet_length)
   def nonce=_ssh_nonce(iv,sequence)
   def encrypted=gcm_encrypt(key,nonce,aad,plaintext)
   mut out=net_u32_list(packet_length)
   out=_ssh_add(out,encrypted.get(0,[]))
   out=_ssh_add(out,encrypted.get(1,[]))
   _=v_zeroize(plaintext)
   out
}

fn ssh_gcm_decrypt_packet(list key,list iv,int sequence,list packet) dict {
   if (key.len!=16&&key.len!=32)||iv.len!=12||sequence<0||packet.len<25||packet.len>SSH_MAX_PACKET+20 { return {"ok":false,"error":NET_EPROTO} }
   def packet_length=(int(packet[0])<<24)|(int(packet[1])<<16)|(int(packet[2])<<8)|int(packet[3])
   if packet_length<5||packet_length>SSH_MAX_PACKET||packet.len!=4+packet_length+16 { return {"ok":false,"error":NET_EPROTO} }
   mut ciphertext=[]
   mut i=4
   while i<4+packet_length { ciphertext=ciphertext.append(int(packet[i])&255) i+=1 }
   mut tag=[]
   while i<packet.len { tag=tag.append(int(packet[i])&255) i+=1 }
   def plain=gcm_decrypt(key,_ssh_nonce(iv,sequence),net_u32_list(packet_length),ciphertext,tag)
   if plain==nil { return {"ok":false,"error":NET_EPROTO} }
   if plain.len!=packet_length||plain.len%16!=0 {
      _=v_zeroize(plain)
      return {"ok":false,"error":NET_EPROTO}
   }
   def padding=int(plain.get(0,0))
   if padding<4||padding>packet_length-2 {
      _=v_zeroize(plain)
      return {"ok":false,"error":NET_EPROTO}
   }
   mut payload=[]
   i=1
   while i<packet_length-padding { payload=payload.append(int(plain.get(i,0))&255) i+=1 }
   _=v_zeroize(plain)
   {"ok":true,"error":NET_OK,"payload":payload,"sequence":sequence+1}
}

fn _ssh_ed25519_key(str blob) dict {
   def alg=_ssh_read_string(blob,0,blob.len)
   if !alg.get("ok",false)||to_str(alg.get("value",""))!="ssh-ed25519" { return {"ok":false} }
   def key=_ssh_read_string(blob,int(alg.get("next",0)),blob.len)
   if !key.get("ok",false)||int(key.get("next",0))!=blob.len||to_str(key.get("value","")).len!=32 { return {"ok":false} }
   {"ok":true,"key":key.get("value","")}
}

fn ssh_ed25519_fingerprint(str host_key_blob) str {
   def parsed=_ssh_ed25519_key(host_key_blob)
   if !parsed.get("ok",false) { return "" }
   def encoded_hash=sha256_bytes(_ssh_list_from_str(host_key_blob))
   mut encoded=bytes_to_base64(encoded_hash)
   while encoded.len>0&&load8(encoded,encoded.len-1)==61 { encoded=_substr(encoded,0,encoded.len-1) }
   "SHA256:"+encoded
}

fn ssh_verify_ed25519_host_pin(str host_key_blob,str expected_fingerprint) bool {
   if expected_fingerprint.len<8||expected_fingerprint.len>64 { return false }
   ssh_ed25519_fingerprint(host_key_blob)==expected_fingerprint
}

fn ssh_verify_ed25519_host_signature(str host_key_blob,str signature_blob,list message) bool {
   def host=_ssh_ed25519_key(host_key_blob)
   if !host.get("ok",false)||signature_blob.len>1024 { return false }
   def alg=_ssh_read_string(signature_blob,0,signature_blob.len)
   if !alg.get("ok",false)||to_str(alg.get("value",""))!="ssh-ed25519" { return false }
   def sig=_ssh_read_string(signature_blob,int(alg.get("next",0)),signature_blob.len)
   if !sig.get("ok",false)||int(sig.get("next",0))!=signature_blob.len||to_str(sig.get("value","")).len!=64 { return false }
   mut pk=[]
   mut sg=[]
   def key=to_str(host.get("key",""))
   def value=to_str(sig.get("value",""))
   mut i=0
   while i<key.len { pk=pk.append(load8(key,i)&255) i+=1 }
   i=0
   while i<value.len { sg=sg.append(load8(value,i)&255) i+=1 }
   ed25519_verify(pk,message,sg)
}

fn _ssh_wire_text(str value) list<int> {
   mut out=[]
   mut i=0
   while i<value.len { out=out.append(load8(value,i)&255) i+=1 }
   out
}

fn _ssh_plain_packet(list payload) list<int> {
   if payload.len==0||payload.len>SSH_MAX_PACKET-64 { return [] }
   mut padding=8-((payload.len+5)%8)
   if padding<4 { padding+=8 }
   def n=payload.len+1+padding
   mut out=net_u32_list(n)
   out=out.append(padding)
   out=_ssh_add(out,payload)
   def random=tls13_random_bytes(padding)
   if random.len!=padding { return [] }
   _ssh_add(out,random)
}

fn _ssh_send_plain(int fd,list payload) bool {
   def packet=_ssh_plain_packet(payload)
   packet.len>0&&write_socket_all(fd,bytes_to_str(packet))==packet.len
}

fn _ssh_read_plain(int fd) dict {
   def head=read_socket_exact(fd,4)
   if head.len!=4 { return {"ok":false} }
   def n=((load8(head,0)&255)<<24)|((load8(head,1)&255)<<16)|((load8(head,2)&255)<<8)|(load8(head,3)&255)
   if n<5||n>SSH_MAX_PACKET||(n+4)%8!=0 { return {"ok":false} }
   def body=read_socket_exact(fd,n)
   if body.len!=n { return {"ok":false} }
   def pad=load8(body,0)&255
   if pad<4||pad>n-2 { return {"ok":false} }
   {"ok":true,"payload":_ssh_list_from_str(_ssh_sub(body,1,n-pad))}
}

fn _ssh_list_from_str(str raw) list<int> {
   mut out=[]
   mut i=0
   while i<raw.len { out=out.append(load8(raw,i)&255) i+=1 }
   out
}

fn _ssh_local_kexinit() list<int> {
   def cookie=tls13_random_bytes(16)
   if cookie.len!=16 { return [] }
   mut out=[20]
   out=_ssh_add(out,cookie)
   out=_ssh_add(out,_ssh_wire_string("curve25519-sha256"))
   out=_ssh_add(out,_ssh_wire_string("ssh-ed25519"))
   out=_ssh_add(out,_ssh_wire_string("aes128-gcm@openssh.com"))
   out=_ssh_add(out,_ssh_wire_string("aes128-gcm@openssh.com"))
   out=_ssh_add(out,_ssh_wire_string("hmac-sha2-256"))
   out=_ssh_add(out,_ssh_wire_string("hmac-sha2-256"))
   out=_ssh_add(out,_ssh_wire_string("none"))
   out=_ssh_add(out,_ssh_wire_string("none"))
   out=_ssh_add(out,_ssh_wire_string(""))
   out=_ssh_add(out,_ssh_wire_string(""))
   _ssh_add(out,[0,0,0,0,0])
}

fn _ssh_contains(list<str> values,str target) bool {
   mut i=0
   while i<values.len { if to_str(values.get(i,""))==target { return true } i+=1 }
   false
}

fn _ssh_send_secure(dict session,list payload) dict {
   def fd=int(session.get("fd",-1))
   def packet=ssh_gcm_encrypt_packet(session.get("c_key",[]),session.get("c_iv",[]),int(session.get("c_nonce_seq",0)),payload)
   if fd<0||packet.len==0||write_socket_all(fd,bytes_to_str(packet))!=packet.len { return {"ok":false,"session":session} }
   {"ok":true,"session":session.set("c_seq",int(session.get("c_seq",0))+1).set("c_nonce_seq",int(session.get("c_nonce_seq",0))+1)}
}

fn _ssh_read_secure(dict session) dict {
   def fd=int(session.get("fd",-1))
   if fd<0 { return {"ok":false,"session":session} }
   def head=read_socket_exact(fd,4)
   if head.len!=4 { return {"ok":false,"session":session} }
   def n=((load8(head,0)&255)<<24)|((load8(head,1)&255)<<16)|((load8(head,2)&255)<<8)|(load8(head,3)&255)
   if n<5||n>SSH_MAX_PACKET { return {"ok":false,"session":session} }
   def rest=read_socket_exact(fd,n+16)
   if rest.len!=n+16 { return {"ok":false,"session":session} }
   mut packet=_ssh_list_from_str(head)
   packet=_ssh_add(packet,_ssh_list_from_str(rest))
   def opened=ssh_gcm_decrypt_packet(session.get("s_key",[]),session.get("s_iv",[]),int(session.get("s_nonce_seq",0)),packet)
   if !opened.get("ok",false) { return {"ok":false,"session":session,"packet":bytes_to_hex(packet)} }
   {"ok":true,"payload":opened.get("payload",[]),"session":session.set("s_seq",int(session.get("s_seq",0))+1).set("s_nonce_seq",int(session.get("s_nonce_seq",0))+1)}
}

fn ssh_send(dict session,list payload) dict {
   if !session.get("secure",false) { return {"ok":false,"session":session} }
   _ssh_send_secure(session,payload)
}

fn ssh_receive(dict session) dict {
   if !session.get("secure",false) { return {"ok":false,"session":session} }
   _ssh_read_secure(session)
}

fn _ssh_payload_u32(list payload,int pos) int {
   if pos<0||pos+4>payload.len { return -1 }
   ((int(payload.get(pos,0))&255)<<24)|((int(payload.get(pos+1,0))&255)<<16)|
   ((int(payload.get(pos+2,0))&255)<<8)|(int(payload.get(pos+3,0))&255)
}

fn ssh_channel_open_session(dict session,int channel_id=0,int window=2097152,int max_packet=32768) dict {
   if !session.get("secure",false)||!session.get("authenticated",false)||channel_id<0||
   window<1024||window>1073741824||max_packet<1024||max_packet>1048576 {
      return {"ok":false,"error":NET_EPROTO,"stage":"channel-open-arguments","session":session}
   }
   if session.get("channel_open",false) { return {"ok":false,"error":NET_EPROTO,"stage":"channel-already-open","session":session} }
   mut payload=[90]
   payload=_ssh_add(payload,_ssh_wire_string("session"))
   payload=_ssh_add(payload,net_u32_list(channel_id))
   payload=_ssh_add(payload,net_u32_list(window))
   payload=_ssh_add(payload,net_u32_list(max_packet))
   def sent=ssh_send(session,payload)
   if !sent.get("ok",false) { return {"ok":false,"error":NET_EPROTO,"stage":"channel-open-send","session":session} }
   session=sent.get("session",session)
   mut attempts=0
   while attempts<16 {
      def reply=ssh_receive(session)
      if !reply.get("ok",false) { return {"ok":false,"error":NET_EPROTO,"stage":"channel-open-receive","session":reply.get("session",session)} }
      session=reply.get("session",session)
      def p=reply.get("payload",[])
      if p.len>0&&int(p.get(0,0))==91 {
         if p.len<17||_ssh_payload_u32(p,1)!=channel_id { return {"ok":false,"error":NET_EPROTO,"stage":"channel-open-confirmation","session":session} }
         def remote_id=_ssh_payload_u32(p,5)
         def remote_window=_ssh_payload_u32(p,9)
         def remote_max=_ssh_payload_u32(p,13)
         if remote_id<0||remote_window<0||remote_max<1024||remote_max>1048576 { return {"ok":false,"error":NET_EPROTO,"stage":"channel-open-window","session":session} }
         session=session.set("channel_open",true).set("channel_local",channel_id).set("channel_remote",remote_id)
         .set("channel_recv_window",window).set("channel_send_window",remote_window)
         .set("channel_recv_max",max_packet).set("channel_send_max",remote_max)
         return {"ok":true,"error":NET_OK,"session":session}
      }
      if p.len>=5&&int(p.get(0,0))==92&&_ssh_payload_u32(p,1)==channel_id {
         return {"ok":false,"error":NET_EPROTO,"stage":"channel-open-rejected","session":session}
      }
      if p.len==0|| (int(p.get(0,0))!=2&&int(p.get(0,0))!=4) {
         return {"ok":false,"error":NET_EPROTO,"stage":"channel-open-message","session":session}
      }
      attempts+=1
   }
   {"ok":false,"error":NET_EPROTO,"stage":"channel-open-timeout","session":session}
}

fn ssh_channel_request(dict session,str request,bool want_reply=true,list request_data=[]) dict {
   if !session.get("channel_open",false)||request.len==0||request.len>128||request_data.len>65536 {
      return {"ok":false,"error":NET_EPROTO,"stage":"channel-request-arguments","session":session}
   }
   mut payload=[98]
   payload=_ssh_add(payload,net_u32_list(int(session.get("channel_remote",-1))))
   payload=_ssh_add(payload,_ssh_wire_string(request))
   payload=payload.append(want_reply?1:0)
   payload=_ssh_add(payload,request_data)
   def sent=ssh_send(session,payload)
   if !sent.get("ok",false) { return {"ok":false,"error":NET_EPROTO,"stage":"channel-request-send","session":session} }
   session=sent.get("session",session)
   if !want_reply { return {"ok":true,"error":NET_OK,"session":session} }
   mut attempts=0
   while attempts<16 {
      def reply=ssh_receive(session)
      if !reply.get("ok",false) { return {"ok":false,"error":NET_EPROTO,"stage":"channel-request-receive","session":reply.get("session",session)} }
      session=reply.get("session",session)
      def p=reply.get("payload",[])
      if p.len>=5&&(int(p.get(0,0))==99||int(p.get(0,0))==100) {
         if _ssh_payload_u32(p,1)!=int(session.get("channel_local",-2)) { return {"ok":false,"error":NET_EPROTO,"stage":"channel-request-recipient","session":session} }
         return {"ok":int(p.get(0,0))==99,"error":int(p.get(0,0))==99?NET_OK:NET_EPROTO,"session":session}
      }
      if p.len==0||(int(p.get(0,0))!=2&&int(p.get(0,0))!=4) {
         return {"ok":false,"error":NET_EPROTO,"stage":"channel-request-message","session":session}
      }
      attempts+=1
   }
   {"ok":false,"error":NET_EPROTO,"stage":"channel-request-timeout","session":session}
}

fn ssh_channel_write(dict session,list data) dict {
   if !session.get("channel_open",false)||data.len==0||data.len>int(session.get("channel_send_max",0))||
   data.len>int(session.get("channel_send_window",0)) { return {"ok":false,"error":NET_EPROTO,"stage":"channel-write-window","session":session} }
   mut payload=[94]
   payload=_ssh_add(payload,net_u32_list(int(session.get("channel_remote",-1))))
   payload=_ssh_add(payload,_ssh_wire_string(bytes_to_str(data)))
   def sent=ssh_send(session,payload)
   if !sent.get("ok",false) { return {"ok":false,"error":NET_EPROTO,"stage":"channel-write-send","session":session} }
   session=sent.get("session",session)
   session=session.set("channel_send_window",int(session.get("channel_send_window",0))-data.len)
   {"ok":true,"error":NET_OK,"session":session,"written":data.len}
}

fn ssh_channel_read(dict session,int max_bytes=32768) dict {
   if !session.get("channel_open",false)||max_bytes<1||max_bytes>int(session.get("channel_recv_max",0)) {
      return {"ok":false,"error":NET_EPROTO,"stage":"channel-read-arguments","session":session}
   }
   mut attempts=0
   while attempts<32 {
      def reply=ssh_receive(session)
      if !reply.get("ok",false) { return {"ok":false,"error":NET_EPROTO,"stage":"channel-read-receive","session":reply.get("session",session)} }
      session=reply.get("session",session)
      def p=reply.get("payload",[])
      if p.len>=9&&int(p.get(0,0))==94 {
         if _ssh_payload_u32(p,1)!=int(session.get("channel_local",-2)) { return {"ok":false,"error":NET_EPROTO,"stage":"channel-read-recipient","session":session} }
         def raw=bytes_to_str(p)
         def data=_ssh_read_string(raw,5,raw.len)
         if !data.get("ok",false)||int(data.get("next",0))!=raw.len||to_str(data.get("value","" )).len>max_bytes { return {"ok":false,"error":NET_EPROTO,"stage":"channel-read-data","session":session} }
         def received=to_str(data.get("value",""))
         mut adjust=[93]
         adjust=_ssh_add(adjust,net_u32_list(int(session.get("channel_remote",-1))))
         adjust=_ssh_add(adjust,net_u32_list(received.len))
         def adjusted=ssh_send(session,adjust)
         if !adjusted.get("ok",false) { return {"ok":false,"error":NET_EPROTO,"stage":"channel-window-adjust","session":session} }
         session=adjusted.get("session",session)
         return {"ok":true,"error":NET_OK,"data":_ssh_list_from_str(received),"session":session}
      }
      if p.len>=5&&int(p.get(0,0))==93&&_ssh_payload_u32(p,1)==int(session.get("channel_local",-2)) {
         def increment=_ssh_payload_u32(p,5)
         if increment<0||int(session.get("channel_send_window",0))+increment>2147483647 { return {"ok":false,"error":NET_EOVERFLOW,"stage":"channel-window-overflow","session":session} }
         session=session.set("channel_send_window",int(session.get("channel_send_window",0))+increment)
      } elif p.len>=5&&(int(p.get(0,0))==96||int(p.get(0,0))==97)&&_ssh_payload_u32(p,1)==int(session.get("channel_local",-2)) {
         return {"ok":false,"error":NET_EPROTO,"stage":int(p.get(0,0))==96?"channel-eof":"channel-closed","session":session}
      } elif p.len==0||(int(p.get(0,0))!=2&&int(p.get(0,0))!=4) {
         return {"ok":false,"error":NET_EPROTO,"stage":"channel-read-message","session":session}
      }
      attempts+=1
   }
   {"ok":false,"error":NET_EPROTO,"stage":"channel-read-timeout","session":session}
}

fn ssh_channel_close(dict session) dict {
   if !session.get("channel_open",false) { return {"ok":true,"error":NET_OK,"session":session} }
   mut payload=[97]
   payload=_ssh_add(payload,net_u32_list(int(session.get("channel_remote",-1))))
   def sent=ssh_send(session,payload)
   if !sent.get("ok",false) { return {"ok":false,"error":NET_EPROTO,"session":session} }
   session=sent.get("session",session)
   session=session.set("channel_open",false)
   {"ok":true,"error":NET_OK,"session":session}
}

fn _ssh_fail(dict session) dict {
   def fd=int(session.get("fd",-1))
   if fd>=0 { _=close_socket(fd) }
   for field in ["c_key","s_key","c_iv","s_iv","ephemeral_private"] {
      def secret=session.get(field,[])
      if is_list(secret) { session=session.set(field,v_zeroize(secret)) }
      else { session=session.set(field,[]) }
   }
   session.set("fd",-1).set("secure",false).set("closed",true)
}

fn ssh_close(dict session) dict { {"ok":true,"session":_ssh_fail(session)} }

fn ssh_handshake(str host,str expected_fingerprint,int port=22,int timeout_ms=10000) dict {
   ssh_connect(host,"","",expected_fingerprint,port,timeout_ms)
}

fn ssh_connect(str host,str user,str password,str expected_fingerprint,int port=22,int timeout_ms=10000) dict {
   if host.len==0||port<1||port>65535||timeout_ms<1||expected_fingerprint.len<8 { return {"ok":false,"error":NET_EPROTO} }
   def fd=socket_connect(host,port)
   if fd<0 { return {"ok":false,"error":NET_EPROTO} }
   _=socket_set_timeout_ms(fd,timeout_ms)
   mut session={"fd":fd,"host":host,"user":user,"secure":false,"closed":false,"c_seq":0,"s_seq":0,
      "c_key":[],"s_key":[],"c_iv":[],"s_iv":[],"ephemeral_private":[]}
   def client_banner="SSH-2.0-Nytrix_1.0\r\n"
   if write_socket_all(fd,client_banner)!=client_banner.len { _=_ssh_fail(session) return {"ok":false,"error":NET_EPROTO} }
   mut server_line=""
   mut attempts=0
   while attempts<10 {
      server_line=read_socket_until(fd,"\n",255)
      if server_line.len==0||server_line.len>255 { _=_ssh_fail(session) return {"ok":false,"error":NET_EPROTO} }
      if startswith(server_line,"SSH-") { break }
      attempts+=1
   }
   def server_ident=ssh_parse_identification(server_line)
   if !server_ident.get("ok",false) { _=_ssh_fail(session) return {"ok":false,"error":NET_EPROTO} }
   def client_ident="SSH-2.0-Nytrix_1.0"
   def client_kex=_ssh_local_kexinit()
   if client_kex.len==0||!_ssh_send_plain(fd,client_kex) { _=_ssh_fail(session) return {"ok":false,"error":NET_EPROTO} }
   def server_kexrow=_ssh_read_plain(fd)
   if !server_kexrow.get("ok",false) { _=_ssh_fail(session) return {"ok":false,"error":NET_EPROTO} }
   def server_kex=server_kexrow.get("payload",[])
   def proposal=ssh_parse_kexinit(bytes_to_str(server_kex))
   if !proposal.get("ok",false)||!_ssh_contains(proposal.get("kex",[]),"curve25519-sha256")||
   !_ssh_contains(proposal.get("host_key",[]),"ssh-ed25519")||
   !_ssh_contains(proposal.get("cipher_s2c",[]),"aes128-gcm@openssh.com")||
   !_ssh_contains(proposal.get("cipher_c2s",[]),"aes128-gcm@openssh.com")||
   !_ssh_contains(proposal.get("compression_s2c",[]),"none")||
   !_ssh_contains(proposal.get("compression_c2s",[]),"none") {
      _=_ssh_fail(session)
      return {"ok":false,"error":NET_EPROTO,"stage":"negotiation"}
   }
   if proposal.get("first_kex_packet_follows",false)&&
   (to_str(proposal.get("kex",[]).get(0,""))!="curve25519-sha256"||to_str(proposal.get("host_key",[]).get(0,""))!="ssh-ed25519") {
      def ignored=_ssh_read_plain(fd)
      if !ignored.get("ok",false) { _=_ssh_fail(session) return {"ok":false,"error":NET_EPROTO} }
   }
   def private=tls13_random_bytes(32)
   if private.len!=32 { _=v_zeroize(private) _=_ssh_fail(session) return {"ok":false,"error":NET_EPROTO} }
   def client_public=x25519_public_key(private)
   if client_public.len!=32 { _=v_zeroize(private) _=_ssh_fail(session) return {"ok":false,"error":NET_EPROTO} }
   mut init=[30]
   init=_ssh_add(init,_ssh_wire_string(bytes_to_str(client_public)))
   if !_ssh_send_plain(fd,init) { _=v_zeroize(private) _=_ssh_fail(session) return {"ok":false,"error":NET_EPROTO} }
   def replyrow=_ssh_read_plain(fd)
   if !replyrow.get("ok",false) { _=v_zeroize(private) _=_ssh_fail(session) return {"ok":false,"error":NET_EPROTO} }
   def reply=replyrow.get("payload",[])
   if reply.len<2||int(reply.get(0,0))!=31 { _=v_zeroize(private) _=_ssh_fail(session) return {"ok":false,"error":NET_EPROTO} }
   def reply_text=bytes_to_str(reply)
   def hostrow=_ssh_read_string(reply_text,1,reply_text.len)
   if !hostrow.get("ok",false) { _=v_zeroize(private) _=_ssh_fail(session) return {"ok":false,"error":NET_EPROTO} }
   def qrow=_ssh_read_string(reply_text,int(hostrow.get("next",0)),reply_text.len)
   if !qrow.get("ok",false) { _=v_zeroize(private) _=_ssh_fail(session) return {"ok":false,"error":NET_EPROTO} }
   def sigrow=_ssh_read_string(reply_text,int(qrow.get("next",0)),reply_text.len)
   if !sigrow.get("ok",false)||int(sigrow.get("next",0))!=reply_text.len { _=v_zeroize(private) _=_ssh_fail(session) return {"ok":false,"error":NET_EPROTO} }
   def host_blob=to_str(hostrow.get("value",""))
   def server_public=_ssh_list_from_str(to_str(qrow.get("value","")))
   def signature_blob=to_str(sigrow.get("value",""))
   if !ssh_verify_ed25519_host_pin(host_blob,expected_fingerprint) { def actual=ssh_ed25519_fingerprint(host_blob) _=v_zeroize(private) _=_ssh_fail(session) return {"ok":false,"error":NET_EPROTO,"stage":"host-pin","actual_fingerprint":actual} }
   def shared=ssh_curve25519_shared(private,server_public)
   _=v_zeroize(private)
   if shared.len!=32 { _=v_zeroize(shared) _=_ssh_fail(session) return {"ok":false,"error":NET_EPROTO,"stage":"curve25519-shared"} }
   def hash=ssh_curve25519_exchange_hash(client_ident,to_str(server_ident.get("line","")),client_kex,server_kex,host_blob,client_public,server_public,shared)
   if hash.len!=32||!ssh_verify_ed25519_host_signature(host_blob,signature_blob,hash) {
      _=v_zeroize(shared)
      _=_ssh_fail(session)
      return {"ok":false,"error":NET_EPROTO,"stage":"host-signature"}
   }
   def km=_ssh_kex_mpint(shared)
   _=v_zeroize(shared)
   def iv_c=ssh_kdf_sha256(km,hash,hash,65,12)
   def iv_s=ssh_kdf_sha256(km,hash,hash,66,12)
   def key_c=ssh_kdf_sha256(km,hash,hash,67,16)
   def key_s=ssh_kdf_sha256(km,hash,hash,68,16)
   _=v_zeroize(km)
   session=session.set("c_iv",iv_c).set("s_iv",iv_s).set("c_key",key_c).set("s_key",key_s)
   if iv_c.len!=12||iv_s.len!=12||key_c.len!=16||key_s.len!=16 {
      _=_ssh_fail(session)
      return {"ok":false,"error":NET_EPROTO,"stage":"kdf"}
   }
   if !_ssh_send_plain(fd,[21]) { _=_ssh_fail(session) return {"ok":false,"error":NET_EPROTO,"stage":"client-newkeys-send"} }
   def newkeys=_ssh_read_plain(fd)
   if !newkeys.get("ok",false)||newkeys.get("payload",[]).len!=1||int(newkeys.get("payload",[]).get(0,0))!=21 {
      _=_ssh_fail(session)
      return {"ok":false,"error":NET_EPROTO,"stage":"server-newkeys-read","payload_len":newkeys.get("payload",[]).len}
   }
   ;; OpenSSH advances the GCM invocation counter before encrypting its first packet.
   session=session.set("c_seq",3).set("s_seq",3).set("c_nonce_seq",0).set("s_nonce_seq",0).set("secure",true).set("session_id",hash)
   if user.len==0&&password.len==0 {
      return {"ok":true,"error":NET_OK,"session":session.set("authenticated",false)}
   }
   mut service=[5]
   service=_ssh_add(service,_ssh_wire_string("ssh-userauth"))
   def service_sent=_ssh_send_secure(session,service)
   if !service_sent.get("ok",false) { _=_ssh_fail(session) return {"ok":false,"error":NET_EPROTO,"stage":"service-send"} }
   session=service_sent.get("session",session)
   def service_reply=_ssh_read_secure(session)
   if !service_reply.get("ok",false) { _=_ssh_fail(session) return {"ok":false,"error":NET_EPROTO,"stage":"service-reply-decrypt"} }
   session=service_reply.get("session",session)
   mut sr=service_reply.get("payload",[])
   mut service_count=0
   while sr.len>0&&int(sr.get(0,0))==7&&service_count<8 {
      def next=_ssh_read_secure(session)
      if !next.get("ok",false) { _=_ssh_fail(session) return {"ok":false,"error":NET_EPROTO} }
      session=next.get("session",session)
      sr=next.get("payload",[])
      service_count+=1
   }
   if sr.len<5||int(sr.get(0,0))!=6 { _=_ssh_fail(session) return {"ok":false,"error":NET_EPROTO} }
   def srtext=bytes_to_str(sr)
   def sname=_ssh_read_string(srtext,1,srtext.len)
   if !sname.get("ok",false)||to_str(sname.get("value",""))!="ssh-userauth" { _=_ssh_fail(session) return {"ok":false,"error":NET_EPROTO} }
   mut auth=[50]
   auth=_ssh_add(auth,_ssh_wire_string(user))
   auth=_ssh_add(auth,_ssh_wire_string("ssh-connection"))
   auth=_ssh_add(auth,_ssh_wire_string("password"))
   auth=auth.append(0)
   auth=_ssh_add(auth,_ssh_wire_string(password))
   def auth_sent=_ssh_send_secure(session,auth)
   _=v_zeroize(auth)
   if !auth_sent.get("ok",false) { _=_ssh_fail(session) return {"ok":false,"error":NET_EPROTO} }
   session=auth_sent.get("session",session)
   def auth_reply=_ssh_read_secure(session)
   if !auth_reply.get("ok",false) { _=_ssh_fail(session) return {"ok":false,"error":NET_EPROTO} }
   session=auth_reply.get("session",session)
   mut ar=auth_reply.get("payload",[])
   mut banner_count=0
   while ar.len>0&&int(ar.get(0,0))==53&&banner_count<8 {
      def next=_ssh_read_secure(session)
      if !next.get("ok",false) { _=_ssh_fail(session) return {"ok":false,"error":NET_EPROTO} }
      session=next.get("session",session)
      ar=next.get("payload",[])
      banner_count+=1
   }
   if ar.len==0||int(ar.get(0,0))!=52 { _=_ssh_fail(session) return {"ok":false,"error":NET_EPROTO,"stage":"userauth"} }
   {"ok":true,"error":NET_OK,"session":session.set("authenticated",true).set("host",host).set("user",user)}
}

fn ssh_parse_identification(str line) dict {
   "Parse the SSH protocol identification line and reject unsupported protocol versions."
   if line.len>255||line.len<9||load8(line,line.len-1)!=10 { return {"ok":false,"error":NET_EPROTO} }
   mut clean=line
   if load8(clean,clean.len-2)==13 { clean=_substr(clean,0,clean.len-2) }
   else { clean=_substr(clean,0,clean.len-1) }
   if !startswith(clean,"SSH-2.0-")&&!startswith(clean,"SSH-1.99-") { return {"ok":false,"error":NET_EPROTO} }
   mut i=0
   while i<clean.len { def c=load8(clean,i) if c<32||c>126 { return {"ok":false,"error":NET_EPROTO} } i+=1 }
   {"ok":true,"error":NET_OK,"software":_substr(clean,8,clean.len),"line":clean}
}

fn ssh_parse_packet(str packet,int block_size=8) dict {
   "Validate a plaintext SSH binary packet envelope; encrypted payloads require negotiated cipher/MAC state."
   if packet.len<6||packet.len>SSH_MAX_PACKET||block_size<8||block_size>256 { return {"ok":false,"error":NET_EPROTO} }
   def n=((load8(packet,0)&255)<<24)|((load8(packet,1)&255)<<16)|((load8(packet,2)&255)<<8)|(load8(packet,3)&255)
   if n<5||n+4!=packet.len||n>SSH_MAX_PACKET||((n+4)%block_size)!=0 { return {"ok":false,"error":NET_EPROTO} }
   def padding=load8(packet,4)&255
   if padding<4||padding>n-2 { return {"ok":false,"error":NET_EPROTO} }
   def payload_len=n-padding-1
   if payload_len<1 { return {"ok":false,"error":NET_EPROTO} }
   {"ok":true,"error":NET_OK,"packet_length":n,"padding_length":padding,
      "message_type":load8(packet,5)&255,"payload":_substr(packet,5,5+payload_len),"consumed":packet.len}
}

#main {
   assert(ssh_parse_identification("SSH-2.0-Nytrix_1.0\r\n").get("ok",false),"SSH identification")
   assert(!ssh_parse_identification("SSH-1.5-old\r\n").get("ok",false),"reject SSHv1")
   print("✓ core.os.net.ssh framing self-test passed")
}
