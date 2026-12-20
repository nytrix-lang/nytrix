;; Keywords: net tls tls13 rfc8446 handshake crypto
;; TLS 1.3 byte-level helpers: HKDF labels, nonce/record framing, ClientHello,
;; and bounded handshake-message reassembly. Socket orchestration is layered on top.
;; Handshake authentication uses the exact transcript; record sequence numbers and
;; traffic secrets belong to one session and are erased by tls13_close/error paths.
;; References:
;; - core.os.net
;; - RFC 8446
module core.os.net.tls13(tls13_hash_len, tls13_expand_label, tls13_derive_secret,
   tls13_nonce, tls13_encrypt_record, tls13_decrypt_record, tls13_client_hello,
   tls13_new_session, tls13_handshake_message, tls13_feed_bytes, tls13_zeroize,
   tls13_derive_handshake_keys, tls13_derive_application_keys, tls13_verify_finished,
   tls13_finished_data, tls13_verify_certificate_verify, tls13_sign_certificate_verify,
   tls13_hrr_transcript, tls13_state_accept,
   tls13_client_hello_quic, tls13_parse_server_hello, tls13_parse_encrypted_extensions, tls13_parse_certificate,
   tls13_parse_certificate_verify, tls13_parse_finished, tls13_parse_client_hello, tls13_random_bytes,
   tls13_client_handshake, tls13_server_handshake, tls13_write_application, tls13_read_application, tls13_close,
   tls13_key_update)
use core
use core.os.net.bytes (net_cat, net_put_u16, net_put_u24, net_be16, net_be24, net_quic_varint)
use core.math.hash (sha256, sha256_bytes, sha384_bytes, sha512_bytes, sha256_hmac, sha384_hmac)
use core.math.hash.hkdf (hkdf_extract, hkdf_expand, hkdf_expand_label)
use core.math.cipher.block.mode.gcm (gcm_encrypt, gcm_decrypt)
use core.math.cipher.symmetric.poly1305 (v_chacha20_poly1305_encrypt, v_chacha20_poly1305_decrypt)
use core.math.bin (bytes_concat, bytes_concat3, zero_list)
use core.math.ct (ct_eq)
use core.math.public_key.ecc.ecdsa (ecdsa_verify_der, ecdsa_verify_sec1)
use core.math.public_key.ecc.edwards (ed25519_verify)
use core.math.public_key.rsa.pss (rsa_pss_verify)
use core.math.bin (bytes_to_long)
use core.os.net.err (NET_OK, NET_EINVAL, NET_EBADRESP, NET_EOVERFLOW, NET_EPROTO, NET_EUNSUP)
use core.os.sys (sys_open, sys_read, sys_close_quiet)
use core.math.bin (bytes_to_str, str_to_bytes)
use core.str (find)
use core.os.net.socket (read_socket_exact, write_socket_all, close_socket, socket_set_timeout_ms, ipv4_parse)
use core.math.public_key.ecc.montgomery (x25519_clamp, x25519_public_key, x25519_derive_shared)
use core.os.net.x509 (x509_parse_der, x509_verify_chain_with_roots, x509_load_system_roots, _x_pss_key_allows)
use core.os.net.sign (tls13_private_key_sign)
use core.math.cipher.symmetric.aes (v_ct_eq_bytes, v_zeroize)

#linux {
   #link "crypto"
   extern "crypto" {
      fn _t_ec_key_new(i32 nid) ptr as "EC_KEY_new_by_curve_name"
      fn _t_ec_key_free(ptr key) as "EC_KEY_free"
      fn _t_ec_key_generate(ptr key) i32 as "EC_KEY_generate_key"
      fn _t_ec_key_private(ptr key) ptr as "EC_KEY_get0_private_key"
      fn _t_ec_key_public(ptr key) ptr as "EC_KEY_get0_public_key"
      fn _t_ec_key_group(ptr key) ptr as "EC_KEY_get0_group"
      fn _t_ec_key_set_private(ptr key, ptr scalar) i32 as "EC_KEY_set_private_key"
      fn _t_ec_point_new(ptr group) ptr as "EC_POINT_new"
      fn _t_ec_point_free(ptr point) as "EC_POINT_free"
      fn _t_ec_point_to_oct(ptr group, ptr point, i32 form, ptr out, u64 out_len, ptr ctx) u64 as "EC_POINT_point2oct"
      fn _t_ec_point_from_oct(ptr group, ptr point, ptr input, u64 input_len, ptr ctx) i32 as "EC_POINT_oct2point"
      fn _t_ec_point_on_curve(ptr group, ptr point, ptr ctx) i32 as "EC_POINT_is_on_curve"
      fn _t_ec_point_infinity(ptr group, ptr point) i32 as "EC_POINT_is_at_infinity"
      fn _t_ecdh_compute(ptr out, u64 out_len, ptr point, ptr key, ptr kdf) i32 as "ECDH_compute_key"
      fn _t_bn_to_bin_pad(ptr value, ptr out, i32 out_len) i32 as "BN_bn2binpad"
      fn _t_bn_from_bin(ptr input, i32 input_len, ptr ret) ptr as "BN_bin2bn"
      fn _t_bn_clear_free(ptr value) as "BN_clear_free"
      fn _t_bn_set_flags(ptr value, i32 flags) as "BN_set_flags"
   }
} #endif

#windows {
   #link "bcrypt.lib"
   extern "" { fn _tls_bcrypt_rng(ptr algorithm, ptr buffer, u32 length, u32 flags) i32 as "BCryptGenRandom" }
} #endif
def TLS13_MAX_PLAIN = 16384
def TLS13_MAX_CIPHER = 16640
def TLS13_MAX_CERTS = 8
def TLS13_MAX_KEY_UPDATES = 1024
def TLS13_AES_128_GCM_SHA256 = 4865
def TLS13_AES_256_GCM_SHA384 = 4866
def TLS13_CHACHA20_POLY1305_SHA256 = 4867

fn _t_secure_x25519_available() bool {
   "TLS key exchange is enabled only where the provider-backed X25519 path is compiled."
   #linux { return true }
   false
}

fn tls13_random_bytes(int n) list<int> {
   "Read cryptographic entropy from the operating-system CSPRNG; return [] on failure."
   if n <= 0 || n > 1048576 { return [] }
   def buf = malloc(n)
   if !buf { return [] }
   mut failed=false
   #windows {
      failed = _tls_bcrypt_rng(0,buf,n,2) != 0
   } #else {
      mut fd=-1
      match sys_open("/dev/urandom",0,0) {
         err(_) -> { failed=true }
         ok(v) -> { fd=int(v) }
      }
      mut off=0
      while !failed && off<n {
         match sys_read(fd,buf+off,n-off) {
            err(_) -> { failed=true }
            ok(v) -> { if int(v)<=0 { failed=true } else { off+=int(v) } }
         }
      }
      if fd>=0 { sys_close_quiet(fd) }
   } #endif
   mut out=[]
   if !failed {
      mut i=0
      while i<n { out=out.append(load8(buf,i)&255) i+=1 }
   }
   memset(buf,0,n)
   free(buf)
   if failed { return [] }
   out
}

fn _t_p256_keypair() dict {
   #linux {
      "Generate P-256 ephemeral key material through OpenSSL's constant-time EC implementation."
      def key=_t_ec_key_new(415)
      def secret=malloc(32)
      def public_buf=malloc(65)
      if !key || !secret || !public_buf {
         if key { _t_ec_key_free(key) }
         if secret { memset(secret,0,32) free(secret) }
         if public_buf { memset(public_buf,0,65) free(public_buf) }
         return {"ok":false}
      }
      memset(secret,0,32)
      memset(public_buf,0,65)
      mut ok=_t_ec_key_generate(key)==1
      mut stage=ok?"generated":"generate failed"
      def group=_t_ec_key_group(key)
      if ok {
         ok=group!=0 && _t_ec_point_to_oct(group,_t_ec_key_public(key),4,public_buf,65,0)==65
         if !ok { stage="public key export failed" }
      }
      if ok {
         ok=_t_bn_to_bin_pad(_t_ec_key_private(key),secret,32)==32
         if !ok { stage="private key export failed" }
      }
      mut private=[]
      mut public=[]
      if ok {
         mut i=0
         while i<32 { private=private.append(load8(secret,i)&255) i+=1 }
         i=0
         while i<65 { public=public.append(load8(public_buf,i)&255) i+=1 }
      }
      _t_ec_key_free(key)
      memset(secret,0,32)
      memset(public_buf,0,65)
      free(secret)
      free(public_buf)
      if ok && (private.len!=32 || public.len!=65) { ok=false stage="material copy failed" }
      if !ok { _=_t_wipe(private) return {"ok":false,"private":private,"stage":stage} }
      return {"ok":true,"private":private,"public":public}
   }
   {"ok":false}
}

fn _t_p256_shared(list private, list peer) list<int> {
   #linux {
      "Derive P-256 ECDH through OpenSSL and mark the private scalar constant-time."
      if private.len!=32 || peer.len!=65 || int(peer.get(0,0))!=4 { return [] }
      def key=_t_ec_key_new(415)
      def scalar_buf=malloc(32)
      def peer_buf=malloc(65)
      def out=malloc(32)
      if !key || !scalar_buf || !peer_buf || !out {
         if key { _t_ec_key_free(key) }
         if scalar_buf { memset(scalar_buf,0,32) free(scalar_buf) }
         if peer_buf { memset(peer_buf,0,65) free(peer_buf) }
         if out { memset(out,0,32) free(out) }
         return []
      }
      mut i=0
      while i<32 { store8(scalar_buf,int(private.get(i,0))&255,i) i+=1 }
      i=0
      while i<65 { store8(peer_buf,int(peer.get(i,0))&255,i) i+=1 }
      memset(out,0,32)
      def scalar=_t_bn_from_bin(scalar_buf,32,0)
      def group=_t_ec_key_group(key)
      def point=group?_t_ec_point_new(group):0
      mut ok=scalar!=0 && point!=0 && _t_ec_key_set_private(key,scalar)==1
      if ok {
         def owned_scalar=_t_ec_key_private(key)
         if owned_scalar { _t_bn_set_flags(owned_scalar,4) } else { ok=false }
      }
      if ok { ok=_t_ec_point_from_oct(group,point,peer_buf,65,0)==1 }
      if ok { ok=_t_ec_point_infinity(group,point)==0 && _t_ec_point_on_curve(group,point,0)==1 }
      if ok { ok=_t_ecdh_compute(out,32,point,key,0)==32 }
      mut shared=[]
      if ok {
         i=0
         while i<32 { shared=shared.append(load8(out,i)&255) i+=1 }
      }
      if point { _t_ec_point_free(point) }
      if scalar { _t_bn_clear_free(scalar) }
      _t_ec_key_free(key)
      memset(scalar_buf,0,32)
      memset(peer_buf,0,65)
      memset(out,0,32)
      free(scalar_buf)
      free(peer_buf)
      free(out)
      return shared
   }
   []
}

fn tls13_hash_len(int suite) int {
   if suite == TLS13_AES_256_GCM_SHA384 { return 48 }
   if suite == TLS13_AES_128_GCM_SHA256 || suite == TLS13_CHACHA20_POLY1305_SHA256 { return 32 }
   0
}

fn _t_hash(int suite, list data) list<int> {
   if suite == TLS13_AES_256_GCM_SHA384 { return sha384_bytes(data) }
   sha256_bytes(data)
}

fn _t_hmac(int suite, list key, list data) list<int> {
   if suite == TLS13_AES_256_GCM_SHA384 { return sha384_hmac(key,data) }
   sha256_hmac(key,data)
}

fn tls13_expand_label(int suite, list secret, str label, list context, int out_len) list<int> {
   if tls13_hash_len(suite) == 0 { return [] }
   if suite == TLS13_AES_256_GCM_SHA384 { return hkdf_expand_label("sha384",secret,label,context,out_len) }
   hkdf_expand_label("sha256",secret,label,context,out_len)
}

fn tls13_derive_secret(int suite, list secret, str label, list transcript_hash) list<int> {
   tls13_expand_label(suite,secret,label,transcript_hash,tls13_hash_len(suite))
}

fn tls13_derive_handshake_keys(int suite, list shared_secret, list transcript_hash) dict {
   def hlen=tls13_hash_len(suite)
   if hlen==0 || shared_secret.len==0 || transcript_hash.len!=hlen { return {"ok":false,"error":NET_EINVAL} }
   def zeros=zero_list(hlen)
   def early=hkdf_extract(suite==TLS13_AES_256_GCM_SHA384 ? "sha384" : "sha256",zeros,zeros)
   def empty_hash=_t_hash(suite,[])
   def derived=tls13_derive_secret(suite,early,"derived",empty_hash)
   def hs=hkdf_extract(suite==TLS13_AES_256_GCM_SHA384 ? "sha384" : "sha256",derived,shared_secret)
   _=_t_wipe(derived)
   def ch=tls13_derive_secret(suite,hs,"c hs traffic",transcript_hash)
   def sh=tls13_derive_secret(suite,hs,"s hs traffic",transcript_hash)
   def key_len=suite==TLS13_AES_128_GCM_SHA256 ? 16 : 32
   def ck=tls13_expand_label(suite,ch,"key",[],key_len)
   def civ=tls13_expand_label(suite,ch,"iv",[],12)
   def sk=tls13_expand_label(suite,sh,"key",[],key_len)
   def siv=tls13_expand_label(suite,sh,"iv",[],12)
   {"ok":true,"early_secret":early,"handshake_secret":hs,"client_hs_secret":ch,
      "server_hs_secret":sh,"client_key":ck,"client_iv":civ,"server_key":sk,"server_iv":siv}
}

fn tls13_derive_application_keys(int suite, list hs_secret, list client_hs, list server_hs, list transcript_hash) dict {
   def hlen=tls13_hash_len(suite)
   if hlen==0 || hs_secret.len!=hlen || transcript_hash.len!=hlen { return {"ok":false,"error":NET_EINVAL} }
   def empty_hash=_t_hash(suite,[])
   def derived=tls13_derive_secret(suite,hs_secret,"derived",empty_hash)
   def zeros=zero_list(hlen)
   def master=hkdf_extract(suite==TLS13_AES_256_GCM_SHA384 ? "sha384" : "sha256",derived,zeros)
   _=_t_wipe(derived)
   def ca=tls13_derive_secret(suite,master,"c ap traffic",transcript_hash)
   def sa=tls13_derive_secret(suite,master,"s ap traffic",transcript_hash)
   def key_len=suite==TLS13_AES_128_GCM_SHA256 ? 16 : 32
   {"ok":true,"master_secret":master,"client_app_secret":ca,"server_app_secret":sa,
      "client_key":tls13_expand_label(suite,ca,"key",[],key_len),
      "client_iv":tls13_expand_label(suite,ca,"iv",[],12),
      "server_key":tls13_expand_label(suite,sa,"key",[],key_len),
      "server_iv":tls13_expand_label(suite,sa,"iv",[],12),
      "client_hs_secret":client_hs,"server_hs_secret":server_hs}
}

fn tls13_finished_data(int suite, list traffic_secret, list transcript_hash) list<int> {
   def hlen=tls13_hash_len(suite)
   if hlen==0 || transcript_hash.len!=hlen { return [] }
   def fin_key=tls13_expand_label(suite,traffic_secret,"finished",[],hlen)
   def verify_data=_t_hmac(suite,fin_key,transcript_hash)
   _=_t_wipe(fin_key)
   verify_data
}

fn tls13_verify_finished(int suite, list traffic_secret, list transcript_hash, list verify_data) bool {
   def hlen=tls13_hash_len(suite)
   if hlen==0 || transcript_hash.len!=hlen || verify_data.len!=hlen { return false }
   def expected=tls13_finished_data(suite,traffic_secret,transcript_hash)
   if expected.len!=verify_data.len { return false }
   v_ct_eq_bytes(expected,verify_data)==1
}

fn _t_cv_input(list transcript_hash) list<int> {
   mut out=[]
   mut i=0
   while i<64 { out=out.append(32) i+=1 }
   out=net_cat(out,_t_bytes("TLS 1.3, server CertificateVerify"))
   out=out.append(0)
   net_cat(out,transcript_hash)
}

fn tls13_verify_certificate_verify(dict cert, int scheme, list transcript_hash, list signature) bool {
   if !cert["ok"] { return false }
   def pk=cert["pubkey"]
   def input=_t_cv_input(transcript_hash)
   if scheme==0x0807 && pk["alg"]=="ed25519" { return ed25519_verify(pk["point"],input,signature) }
   if scheme==0x0403 && pk["alg"]=="p256" { return ecdsa_verify_sec1(sha256_bytes(input),signature,pk["point"],"p256") }
   if scheme==0x0503 && pk["alg"]=="p384" { return ecdsa_verify_sec1(sha384_bytes(input),signature,pk["point"],"p384") }
   if scheme==0x0603 && pk["alg"]=="p521" { return ecdsa_verify_sec1(sha512_bytes(input),signature,pk["point"],"p521") }
   if scheme==0x0804 && pk["alg"]=="rsa" { return rsa_pss_verify(input,signature,bytes_to_long(pk["e"]),bytes_to_long(pk["n"]),"sha256",32) }
   if scheme==0x0805 && pk["alg"]=="rsa" { return rsa_pss_verify(input,signature,bytes_to_long(pk["e"]),bytes_to_long(pk["n"]),"sha384",48) }
   if scheme==0x0806 && pk["alg"]=="rsa" { return rsa_pss_verify(input,signature,bytes_to_long(pk["e"]),bytes_to_long(pk["n"]),"sha512",64) }
   if scheme==0x0809 && _x_pss_key_allows(pk,"sha256",32) && pk["alg"]=="rsa-pss" { return rsa_pss_verify(input,signature,bytes_to_long(pk["e"]),bytes_to_long(pk["n"]),"sha256",32) }
   if scheme==0x080a && _x_pss_key_allows(pk,"sha384",48) && pk["alg"]=="rsa-pss" { return rsa_pss_verify(input,signature,bytes_to_long(pk["e"]),bytes_to_long(pk["n"]),"sha384",48) }
   if scheme==0x080b && _x_pss_key_allows(pk,"sha512",64) && pk["alg"]=="rsa-pss" { return rsa_pss_verify(input,signature,bytes_to_long(pk["e"]),bytes_to_long(pk["n"]),"sha512",64) }
   false
}

fn tls13_sign_certificate_verify(str private_key_pem, int scheme, list transcript_hash) dict {
   "Sign the RFC 8446 CertificateVerify input through the native private-key provider."
   ;; The transcript hash length is determined by the negotiated cipher suite,
   ;; independently of the CertificateVerify signature scheme.
   if (transcript_hash.len!=32 && transcript_hash.len!=48) ||
      (scheme!=0x0403 && scheme!=0x0503 && scheme!=0x0603 && scheme!=0x0804 && scheme!=0x0805 && scheme!=0x0806 &&
       scheme!=0x0807 && scheme!=0x0809 && scheme!=0x080a && scheme!=0x080b) {
      return {"ok":false,"error":"invalid CertificateVerify parameters"}
   }
   def signed=tls13_private_key_sign(private_key_pem,_t_cv_input(transcript_hash),scheme)
   if !signed.get("ok",false) { return signed }
   {"ok":true,"scheme":scheme,"signature":signed.get("signature",[])}
}

fn tls13_hrr_transcript(int suite, list client_hello, list hrr) list<int> {
   def hlen=tls13_hash_len(suite)
   if hlen==0 || client_hello.len<4 || hrr.len<4 { return [] }
   def hash=_t_hash(suite,client_hello)
   mut synthetic=[254]
   synthetic=net_put_u24(synthetic,hash.len)
   synthetic=net_cat(synthetic,hash)
   net_cat(synthetic,hrr)
}

fn tls13_state_accept(dict session, int msg_type) dict {
   def state=int(session["state"])
   mut next=-1
   if state==0 && msg_type==1 { next=1 }
   if state==1 && msg_type==2 { next=2 }
   if state==2 && msg_type==8 { next=3 }
   if state==3 && msg_type==13 { next=4 }
   if state==3 && msg_type==11 { next=5 }
   if state==4 && msg_type==11 { next=5 }
   if state==5 && msg_type==15 { next=6 }
   if state==6 && msg_type==20 { next=7 }
   if next<0 { return {"ok":false,"error":NET_EPROTO,"session":session} }
   session["state"]=next
   {"ok":true,"session":session}
}

fn _t_seq_be(int seq) list<int> {
   mut be=list(8)
   mut q=seq
   mut i=0
   while i<8 {
      be[7-i]=q%256
      q=q/256
      i+=1
   }
   be
}

fn tls13_nonce(list iv, int seq) list<int> {
   if iv.len != 12 || seq < 0 { return [] }
   mut out=list(12)
   mut i=0
   while i<4 {
      out[i]=int(iv[i]) & 255
      i+=1
   }
   def seq_bytes=_t_seq_be(seq)
   i=0
   while i<8 {
      out[i+4]=(int(iv[i+4]) & 255) ^ (int(seq_bytes[i]) & 255)
      i+=1
   }
   out
}

fn _t_header(int typ, int n) list<int> {
   [typ,3,3,(n >> 8) & 255,n & 255]
}

fn tls13_encrypt_record(int suite, list key, list iv, int seq, int content_type, list plaintext, int pad=0) dict {
   if seq < 0 || seq >= 9223372036854775807 || plaintext.len > TLS13_MAX_PLAIN || pad < 0 || pad > 255 ||
   (content_type != 20 && content_type != 21 && content_type != 22 && content_type != 23) { return {"ok":false,"error":NET_EINVAL} }
   if iv.len != 12 { return {"ok":false,"error":NET_EINVAL} }
   def inner = net_cat(net_cat(plaintext,[content_type]),zero_list(pad))
   def body_len = inner.len + 16
   if body_len > TLS13_MAX_CIPHER { return {"ok":false,"error":NET_EOVERFLOW} }
   def hdr = _t_header(23,body_len)
   def nonce = tls13_nonce(iv,seq)
   mut sealed = []
   if suite == TLS13_CHACHA20_POLY1305_SHA256 {
      if key.len != 32 { return {"ok":false,"error":NET_EINVAL} }
      def aead=v_chacha20_poly1305_encrypt(key,nonce,hdr,inner)
      if !aead.get("ok",false) { return {"ok":false,"error":NET_EPROTO} }
      sealed=[aead.get("ct",[]),aead.get("tag",[])]
   } elif suite == TLS13_AES_128_GCM_SHA256 || suite == TLS13_AES_256_GCM_SHA384 {
      if (suite == TLS13_AES_128_GCM_SHA256 && key.len != 16) || (suite == TLS13_AES_256_GCM_SHA384 && key.len != 32) { return {"ok":false,"error":NET_EINVAL} }
      sealed = gcm_encrypt(key,nonce,hdr,inner)
   } else { return {"ok":false,"error":NET_EINVAL} }
   if !is_list(sealed) || sealed.len != 2 { return {"ok":false,"error":NET_EPROTO} }
   def record = net_cat(net_cat(hdr,sealed.get(0)),sealed.get(1))
   {"ok":true,"record":record,"next_seq":seq+1}
}

fn tls13_decrypt_record(int suite, list key, list iv, int seq, list record) dict {
   if seq < 0 || seq >= 9223372036854775807 || record.len < 5 { return {"ok":false,"error":NET_EINVAL} }
   if iv.len != 12 || (suite == TLS13_AES_128_GCM_SHA256 && key.len != 16) ||
   (suite == TLS13_AES_256_GCM_SHA384 && key.len != 32) ||
   (suite == TLS13_CHACHA20_POLY1305_SHA256 && key.len != 32) { return {"ok":false,"error":NET_EINVAL} }
   if record[0] != 23 || record[1] != 3 || record[2] != 3 { return {"ok":false,"error":NET_EPROTO} }
   def n = ((int(record[3]) & 255) << 8) | (int(record[4]) & 255)
   if n < 17 || n > TLS13_MAX_CIPHER || record.len != n + 5 { return {"ok":false,"error":NET_EBADRESP} }
   mut list<int> ct=list(n-16)
   __list_set_len(ct,n-16)
   mut i=5
   while i < 5+n-16 {
      ct[i-5]=int(record[i]) & 255
      i+=1
   }
   mut list<int> tag=list(16)
   __list_set_len(tag,16)
   i=5+n-16
   while i < 5+n {
      tag[i-(5+n-16)]=int(record[i]) & 255
      i+=1
   }
   def hdr = [23,3,3,(n >> 8) & 255,n & 255]
   def nonce = tls13_nonce(iv,seq)
   mut plain = nil
   if suite == TLS13_CHACHA20_POLY1305_SHA256 {
      def aead=v_chacha20_poly1305_decrypt(key,nonce,hdr,ct,tag)
      if aead.get("ok",false) { plain=aead.get("pt",[]) }
   } elif suite == TLS13_AES_128_GCM_SHA256 || suite == TLS13_AES_256_GCM_SHA384 {
      plain = gcm_decrypt(key,nonce,hdr,ct,tag)
   } else { return {"ok":false,"error":NET_EINVAL} }
   if !is_list(plain) || plain.len == 0 { return {"ok":false,"error":NET_EPROTO} }
   mut end=plain.len
   while end > 0 && int(plain[end-1]) == 0 { end-=1 }
   if end == 0 { return {"ok":false,"error":NET_EPROTO} }
   def typ = int(plain[end-1]) & 255
   if typ != 20 && typ != 21 && typ != 22 && typ != 23 { return {"ok":false,"error":NET_EPROTO} }
   if end-1 > TLS13_MAX_PLAIN { return {"ok":false,"error":NET_EOVERFLOW} }
   mut list<int> content=list(end-1)
   __list_set_len(content,end-1)
   i=0
   while i < end-1 {
      content[i]=int(plain[i]) & 255
      i+=1
   }
   {"ok":true,"type":typ,"content":content,"next_seq":seq+1}
}

fn _t_bytes(str s) list<int> {
   mut out=list(s.len)
   mut i=0
   while i<s.len {
      out[i]=load8(s,i) & 255
      i+=1
   }
   out
}

fn _t_take(list b, int p, int n) list<int> {
   if p<0 || n<0 || p+n>b.len { return [] }
   mut out=[]
   mut i=0
   while i<n {
      out=out.append(int(b[p+i]) & 255)
      i+=1
   }
   out
}

fn _t_session_id_echo_ok(dict sh, list sent) bool {
   ;; RFC 8446 section 4.1.3: legacy_session_id_echo must match the value the
   ;; client sent in its ClientHello, including on a HelloRetryRequest.
   def got=sh.get("session_id",[])
   if !is_list(got) || got.len!=sent.len { return false }
   mut i=0
   while i<sent.len {
      if (int(got[i])&255)!=(int(sent[i])&255) { return false }
      i+=1
   }
   true
}

fn _t_hrr_random(list b) bool {
   def h=[207,33,173,116,229,154,97,17,190,29,140,2,30,101,184,145,194,162,17,22,122,187,140,94,7,158,9,226,200,168,51,156]
   if b.len!=32 { return false }
   mut i=0
   while i<32 {
      if int(b[i])!=int(h[i]) { return false }
      i+=1
   }
   true
}

fn tls13_parse_server_hello(list b) dict {
   if b.len<40 || net_be16(b,0)!=0x0303 { return {"ok":false,"error":NET_EBADRESP} }
   def random=_t_take(b,2,32)
   mut p=34
   def sid_len=int(b[p]) & 255
   p+=1
   if sid_len>32 || p+sid_len+5>b.len { return {"ok":false,"error":NET_EBADRESP} }
   def sid=_t_take(b,p,sid_len)
   p+=sid_len
   def suite=net_be16(b,p)
   p+=2
   if b[p]!=0 { return {"ok":false,"error":NET_EPROTO} }
   p+=1
   def ext_len=net_be16(b,p)
   p+=2
   if ext_len<0 || p+ext_len!=b.len { return {"ok":false,"error":NET_EBADRESP} }
   mut version_ok=false
   mut group=-1
   mut share=[]
   mut seen=[]
   def hrr=_t_hrr_random(random)
   while p<b.len {
      if p+4>b.len { return {"ok":false,"error":NET_EBADRESP} }
      def typ=net_be16(b,p)
      def n=net_be16(b,p+2)
      p+=4
      if n<0 || p+n>b.len { return {"ok":false,"error":NET_EBADRESP} }
      ;; RFC 8446 section 4.2: an extension MUST NOT appear twice. Reject
      ;; duplicates so the client and any middlebox cannot disagree on which
      ;; copy is authoritative.
      mut si=0
      while si<seen.len {
         if int(seen[si])==typ { return {"ok":false,"error":NET_EPROTO} }
         si+=1
      }
      seen=seen.append(typ)
      if typ==43 {
         if n!=2 || net_be16(b,p)!=0x0304 { return {"ok":false,"error":NET_EPROTO} }
         version_ok=true
      }
      if typ==51 {
         if hrr {
            if n!=2 { return {"ok":false,"error":NET_EBADRESP} }
            group=net_be16(b,p)
         } else {
            if n<4 { return {"ok":false,"error":NET_EBADRESP} }
            group=net_be16(b,p)
            def key_len=net_be16(b,p+2)
            if (group==29 && key_len!=32) || (group==23 && key_len!=65) || (group!=29 && group!=23) || n!=key_len+4 {
               return {"ok":false,"error":NET_EBADRESP}
            }
            share=_t_take(b,p+4,key_len)
         }
      }
      p+=n
   }
   if suite!=TLS13_AES_128_GCM_SHA256 && suite!=TLS13_AES_256_GCM_SHA384 && suite!=TLS13_CHACHA20_POLY1305_SHA256 { return {"ok":false,"error":NET_EPROTO} }
   if !version_ok || (group!=29 && group!=23) { return {"ok":false,"error":NET_EPROTO} }
   if !hrr && ((group==29 && share.len!=32) || (group==23 && share.len!=65)) { return {"ok":false,"error":NET_EPROTO} }
   {"ok":true,"hrr":hrr,"suite":suite,"group":group,"key_share":share,"session_id":sid,"random":random}
}

fn tls13_parse_encrypted_extensions(list b) dict {
   if b.len<2 { return {"ok":false,"error":NET_EBADRESP} }
   def n=net_be16(b,0)
   if n!=b.len-2 { return {"ok":false,"error":NET_EBADRESP} }
   mut p=2
   mut alpn=""
   mut quic_transport_parameters=[]
   mut quic_transport_parameters_seen=false
   mut seen=[]
   while p<b.len {
      if p+4>b.len { return {"ok":false,"error":NET_EBADRESP} }
      def typ=net_be16(b,p)
      def size=net_be16(b,p+2)
      p+=4
      if size<0 || p+size>b.len { return {"ok":false,"error":NET_EBADRESP} }
      ;; RFC 8446 section 4.2: no repeated extensions. This also covers ALPN
      ;; and QUIC transport parameters, which were the two that could differ
      ;; between a parser and an intermediary.
      mut si=0
      while si<seen.len {
         if int(seen[si])==typ { return {"ok":false,"error":NET_EPROTO} }
         si+=1
      }
      seen=seen.append(typ)
      if typ==16 {
         if size<3 { return {"ok":false,"error":NET_EBADRESP} }
         def list_len=net_be16(b,p)
         def name_len=int(b[p+2]) & 255
         if list_len!=size-2 || name_len+3!=size { return {"ok":false,"error":NET_EBADRESP} }
         def name=_t_take(b,p+3,name_len)
         if name==[104,50] { alpn="h2" }
         if name==[104,116,116,112,47,49,46,49] { alpn="http/1.1" }
         if name==[104,51] { alpn="h3" }
         if alpn=="" { return {"ok":false,"error":NET_EPROTO} }
      }
      if typ==57 {
         quic_transport_parameters_seen=true
         quic_transport_parameters=_t_take(b,p,size)
      }
      p+=size
   }
   {"ok":true,"alpn":alpn,"quic_transport_parameters":quic_transport_parameters,
      "quic_transport_parameters_seen":quic_transport_parameters_seen}
}

fn tls13_parse_certificate(list b) dict {
   if b.len<4 { return {"ok":false,"error":NET_EBADRESP} }
   mut p=0
   def ctx_len=int(b[p]) & 255
   p+=1
   if p+ctx_len+3>b.len { return {"ok":false,"error":NET_EBADRESP} }
   p+=ctx_len
   def list_len=net_be24(b,p)
   p+=3
   if list_len<0 || p+list_len!=b.len { return {"ok":false,"error":NET_EBADRESP} }
   def list_end=p+list_len
   mut certs=[]
   while p<list_end {
      if p+3>list_end { return {"ok":false,"error":NET_EBADRESP} }
      def n=net_be24(b,p)
      p+=3
      if n<=0 || n>1048576 || p+n+2>list_end { return {"ok":false,"error":NET_EBADRESP} }
      certs=certs.append(_t_take(b,p,n))
      p+=n
      def ext_len=net_be16(b,p)
      p+=2
      if ext_len<0 || p+ext_len>list_end { return {"ok":false,"error":NET_EBADRESP} }
      p+=ext_len
      if certs.len>TLS13_MAX_CERTS { return {"ok":false,"error":NET_EOVERFLOW} }
   }
   if certs.len==0 { return {"ok":false,"error":NET_EPROTO} }
   {"ok":true,"certificates":certs}
}

fn tls13_parse_certificate_verify(list b) dict {
   if b.len<4 { return {"ok":false,"error":NET_EBADRESP} }
   def scheme=net_be16(b,0)
   def n=net_be16(b,2)
   if n<=0 || n!=b.len-4 { return {"ok":false,"error":NET_EBADRESP} }
   {"ok":true,"scheme":scheme,"signature":_t_take(b,4,n)}
}

fn tls13_parse_finished(list b, int suite) dict {
   if b.len!=tls13_hash_len(suite) { return {"ok":false,"error":NET_EBADRESP} }
   {"ok":true,"verify_data":b}
}

fn tls13_parse_client_hello(list message) dict {
   "Parse the bounded TLS 1.3 ClientHello fields used by the native server."
   if message.len>65535 { return {"ok":false,"error":NET_EOVERFLOW} }
   def hs=tls13_handshake_message(message)
   if !hs.get("ok",false) || int(hs.get("type",0))!=1 { return {"ok":false,"error":NET_EBADRESP} }
   def b=hs.get("body",[])
   if b.len<41 || net_be16(b,0)!=0x0303 { return {"ok":false,"error":NET_EPROTO,"stage":"legacy-version"} }
   def random=_t_take(b,2,32)
   mut p=34
   def sid_len=int(b[p])&255
   p+=1
   if sid_len>32 || p+sid_len+2>b.len { return {"ok":false,"error":NET_EBADRESP} }
   def sid=_t_take(b,p,sid_len)
   p+=sid_len
   def suites_len=net_be16(b,p)
   p+=2
   if suites_len<2 || suites_len%2!=0 || p+suites_len+1>b.len { return {"ok":false,"error":NET_EBADRESP} }
   mut suites=[]
   mut i=p
   while i<p+suites_len { suites=suites.append(net_be16(b,i)) i+=2 }
   p+=suites_len
   def compression_len=int(b[p])&255
   p+=1
   if compression_len!=1 || p+compression_len+2>b.len || (int(b[p])&255)!=0 { return {"ok":false,"error":NET_EPROTO,"stage":"compression"} }
   p+=compression_len
   def ext_len=net_be16(b,p)
   p+=2
   if ext_len!=b.len-p { return {"ok":false,"error":NET_EBADRESP} }
   mut seen=[]
   mut tls13=false
   mut groups=[]
   mut key_share=[]
   mut sigalgs=[]
   mut alpn=[]
   mut sni=""
   while p<b.len {
      if p+4>b.len { return {"ok":false,"error":NET_EBADRESP} }
      def typ=net_be16(b,p)
      def n=net_be16(b,p+2)
      p+=4
      if n<0 || p+n>b.len { return {"ok":false,"error":NET_EBADRESP} }
      mut si=0
      while si<seen.len { if int(seen[si])==typ { return {"ok":false,"error":NET_EPROTO} } si+=1 }
      seen=seen.append(typ)
      if typ==43 {
         if n<3 || (int(b[p])&255)!=n-1 || ((n-1)%2)!=0 { return {"ok":false,"error":NET_EBADRESP} }
         mut q=p+1
         while q<p+n { if net_be16(b,q)==0x0304 { tls13=true } q+=2 }
      } elif typ==10 {
         if n<2 || net_be16(b,p)!=n-2 || ((n-2)%2)!=0 { return {"ok":false,"error":NET_EBADRESP} }
         mut q=p+2
         while q<p+n { groups=groups.append(net_be16(b,q)) q+=2 }
      } elif typ==51 {
         if n<2 || net_be16(b,p)!=n-2 { return {"ok":false,"error":NET_EBADRESP} }
         mut q=p+2
         while q<p+n {
            if q+4>p+n { return {"ok":false,"error":NET_EBADRESP} }
            def group=net_be16(b,q)
            def key_len=net_be16(b,q+2)
            q+=4
            if key_len==0 || q+key_len>p+n { return {"ok":false,"error":NET_EBADRESP} }
            if group==29 {
               if key_share.len>0 || key_len!=32 { return {"ok":false,"error":NET_EPROTO,"stage":"x25519-key-share"} }
               key_share=_t_take(b,q,key_len)
            }
            q+=key_len
         }
      } elif typ==13 {
         if n<4 || net_be16(b,p)!=n-2 || ((n-2)%2)!=0 { return {"ok":false,"error":NET_EBADRESP} }
         mut q=p+2
         while q<p+n { sigalgs=sigalgs.append(net_be16(b,q)) q+=2 }
      } elif typ==16 {
         if n<2 || net_be16(b,p)!=n-2 { return {"ok":false,"error":NET_EBADRESP} }
         mut q=p+2
         while q<p+n {
            def name_len=int(b[q])&255
            q+=1
            if name_len==0 || q+name_len>p+n { return {"ok":false,"error":NET_EBADRESP} }
            alpn=alpn.append(bytes_to_str(_t_take(b,q,name_len)))
            q+=name_len
         }
      } elif typ==0 {
         if n<2 || net_be16(b,p)!=n-2 { return {"ok":false,"error":NET_EBADRESP} }
         mut q=p+2
         while q<p+n {
            if q+3>p+n { return {"ok":false,"error":NET_EBADRESP} }
            def name_type=int(b[q])&255
            def name_len=net_be16(b,q+1)
            q+=3
            if q+name_len>p+n { return {"ok":false,"error":NET_EBADRESP} }
            if name_type==0 {
               if sni.len>0 || name_len==0 || name_len>253 { return {"ok":false,"error":NET_EPROTO,"stage":"sni"} }
               sni=bytes_to_str(_t_take(b,q,name_len))
            }
            q+=name_len
         }
      }
      p+=n
   }
   if !tls13 || key_share.len!=32 ||
      (!suites.contains(TLS13_AES_128_GCM_SHA256) &&
       !suites.contains(TLS13_AES_256_GCM_SHA384) &&
       !suites.contains(TLS13_CHACHA20_POLY1305_SHA256)) ||
       (!sigalgs.contains(0x0807) && !sigalgs.contains(0x0403) && !sigalgs.contains(0x0503) && !sigalgs.contains(0x0603) &&
       !sigalgs.contains(0x0804) && !sigalgs.contains(0x0805) && !sigalgs.contains(0x0806) &&
       !sigalgs.contains(0x0809) && !sigalgs.contains(0x080a) && !sigalgs.contains(0x080b)) {
      return {"ok":false,"error":NET_EPROTO,"stage":"required-extension-or-suite-missing","tls13":tls13,"key_share_len":key_share.len,
         "cipher_suites":suites,"signature_algorithms":sigalgs}
   }
   {"ok":true,"random":random,"session_id":sid,"cipher_suites":suites,"groups":groups,
      "key_share":key_share,"signature_algorithms":sigalgs,"alpn":alpn,"sni":sni}
}

fn tls13_client_hello(str host, list random, list key_share, list session_id=[], str alpn_preference="h2", int key_share_group=29) list<int> {
   if host.len == 0 || host.len > 253 || random.len != 32 || session_id.len > 32 { return [] }
   if (key_share_group==29 && key_share.len!=32) || (key_share_group==23 && key_share.len!=65) || (key_share_group!=29 && key_share_group!=23) { return [] }
   def sid = session_id
   mut body=[]
   body=net_put_u16(body,0x0303)
   body=net_cat(body,random)
   body=net_cat(body,[sid.len])
   body=net_cat(body,sid)
   body=net_put_u16(body,6)
   body=net_put_u16(body,0x1301)
   body=net_put_u16(body,0x1302)
   body=net_put_u16(body,0x1303)
   body=net_cat(body,[1,0])
   mut exts=[]
   ;; SNI extension. RFC 6066 section 3: literal IPv4/IPv6 addresses are not
   ;; permitted in HostName, so an IP host sends no server_name.
   if ipv4_parse(host)==0 && find(host,":")<0 {
      def hn=_t_bytes(host)
      mut sni=net_put_u16([],hn.len+3)
      sni=net_cat(sni,[0])
      sni=net_put_u16(sni,hn.len)
      sni=net_cat(sni,hn)
      exts=net_put_u16(exts,0)
      exts=net_put_u16(exts,sni.len)
      exts=net_cat(exts,sni)
   }
   ;; supported_groups: X25519 + secp256r1
   exts=net_put_u16(exts,10)
   exts=net_put_u16(exts,6)
   exts=net_put_u16(exts,4)
   exts=net_put_u16(exts,29)
   exts=net_put_u16(exts,23)
   ;; signature_algorithms
   exts=net_put_u16(exts,13)
   exts=net_put_u16(exts,22)
   exts=net_put_u16(exts,20)
   exts=net_put_u16(exts,0x0804)
   exts=net_put_u16(exts,0x0805)
   exts=net_put_u16(exts,0x0806)
   exts=net_put_u16(exts,0x0809)
   exts=net_put_u16(exts,0x080a)
   exts=net_put_u16(exts,0x080b)
   exts=net_put_u16(exts,0x0403)
   exts=net_put_u16(exts,0x0503)
   exts=net_put_u16(exts,0x0603)
   exts=net_put_u16(exts,0x0807)
   ;; Non-HTTP protocols omit ALPN. HTTP callers advertise their selected protocol.
   if alpn_preference!="none" {
      mut alpn_names=[2,104,50,8,104,116,116,112,47,49,46,49]
      if alpn_preference=="http/1.1" { alpn_names=[8,104,116,116,112,47,49,46,49] }
      elif alpn_preference=="h2" { alpn_names=[2,104,50] }
      elif alpn_preference=="h3" { alpn_names=[2,104,51] }
      def alpn=net_cat(net_put_u16([],alpn_names.len),alpn_names)
      exts=net_put_u16(exts,16)
      exts=net_put_u16(exts,alpn.len)
      exts=net_cat(exts,alpn)
   }
   ;; supported_versions: TLS 1.3 only
   exts=net_put_u16(exts,43)
   exts=net_put_u16(exts,3)
   exts=net_cat(exts,[2,3,4])
   ;; key_share with X25519
   mut ks=net_put_u16([],4+key_share.len)
   ks=net_put_u16(ks,key_share_group)
   ks=net_put_u16(ks,key_share.len)
   ks=net_cat(ks,key_share)
   exts=net_put_u16(exts,51)
   exts=net_put_u16(exts,ks.len)
   exts=net_cat(exts,ks)
   body=net_put_u16(body,exts.len)
   body=net_cat(body,exts)
   mut msg=[1]
   msg=net_put_u24(msg,body.len)
   net_cat(msg,body)
}

fn tls13_client_hello_quic(str host,list random,list key_share,list source_cid,
   list session_id=[]) list<int> {
   "Build a TLS 1.3 ClientHello with ALPN h3 and the mandatory QUIC transport parameters."
   if source_cid.len>20 { return [] }
   def hello=tls13_client_hello(host,random,key_share,session_id,"h3",29)
   if hello.len<44 { return [] }
   mut p=39+int(hello[38])
   if p+2>hello.len { return [] }
   def cipher_len=((int(hello[p])&255)<<8)|(int(hello[p+1])&255)
   p+=2+cipher_len
   if p>=hello.len { return [] }
   def compression_len=int(hello[p])&255
   p+=1+compression_len
   if p+2>hello.len { return [] }
   def extensions_len_pos=p
   def extensions_len=((int(hello[p])&255)<<8)|(int(hello[p+1])&255)
   p+=2
   if p+extensions_len!=hello.len { return [] }
   mut transport=[]
   ;; Advertise bounded flow-control limits and the source CID used by QUIC.
   transport=net_cat(transport,net_quic_varint(3))
   transport=net_cat(transport,net_quic_varint(2))
   transport=net_cat(transport,net_quic_varint(1200))
   transport=net_cat(transport,net_quic_varint(4))
   transport=net_cat(transport,net_quic_varint(4))
   transport=net_cat(transport,net_quic_varint(1048576))
   transport=net_cat(transport,net_quic_varint(5))
   transport=net_cat(transport,net_quic_varint(4))
   transport=net_cat(transport,net_quic_varint(262144))
   transport=net_cat(transport,net_quic_varint(6))
   transport=net_cat(transport,net_quic_varint(4))
   transport=net_cat(transport,net_quic_varint(262144))
   transport=net_cat(transport,net_quic_varint(7))
   transport=net_cat(transport,net_quic_varint(4))
   transport=net_cat(transport,net_quic_varint(262144))
   transport=net_cat(transport,net_quic_varint(8))
   transport=net_cat(transport,net_quic_varint(2))
   transport=net_cat(transport,net_quic_varint(100))
   transport=net_cat(transport,net_quic_varint(9))
   transport=net_cat(transport,net_quic_varint(2))
   transport=net_cat(transport,net_quic_varint(100))
   transport=net_cat(transport,net_quic_varint(14))
   transport=net_cat(transport,net_quic_varint(1))
   transport=net_cat(transport,net_quic_varint(2))
   transport=net_cat(transport,net_quic_varint(15))
   transport=net_cat(transport,net_quic_varint(source_cid.len))
   transport=net_cat(transport,source_cid)
   if transport.len>65531 { return [] }
   mut ext=net_put_u16([],57)
   ext=net_put_u16(ext,transport.len)
   ext=net_cat(ext,transport)
   def new_ext_len=extensions_len+ext.len
   if new_ext_len>65535 { return [] }
   mut out=[]
   mut i=0
   while i<extensions_len_pos { out=out.append(int(hello[i])&255) i+=1 }
   out=net_put_u16(out,new_ext_len)
   i=p
   while i<hello.len { out=out.append(int(hello[i])&255) i+=1 }
   out=net_cat(out,ext)
   def body_len=out.len-4
   out[1]=(body_len>>16)&255
   out[2]=(body_len>>8)&255
   out[3]=body_len&255
   out
}

fn tls13_new_session() dict {
   {"state":0,"hrr_seen":false,"suite":0,"seq_in":0,"seq_out":0,
      "key_updates_in":0,"key_updates_out":0,
      "transcript":list(0),"hs_frag":list(0),"plain_in":list(0),"ephem_priv":zero_list(32),
      "hs_secret":zero_list(48),"c_hs_secret":zero_list(48),"s_hs_secret":zero_list(48),
      "master_secret":zero_list(48),"keys_active":false,"alpn":""}
}

fn tls13_handshake_message(any data) dict {
   if !is_list(data) || data.len < 4 { return {"ok":false,"error":NET_EBADRESP} }
   def n=((int(data[1]) & 255) << 16) | ((int(data[2]) & 255) << 8) | (int(data[3]) & 255)
   if n > 1048576 || data.len != n+4 { return {"ok":false,"error":NET_EBADRESP} }
   mut body=[]
   mut i=4
   while i<data.len {
      body=body.append(int(data[i]) & 255)
      i+=1
   }
   {"ok":true,"type":int(data[0]) & 255,"body":body,"raw":data}
}

fn tls13_feed_bytes(dict session, list data) dict {
   if !is_list(data) || session["hs_frag"].len + data.len > 1048576 { return {"ok":false,"error":NET_EOVERFLOW} }
   session["hs_frag"]=net_cat(session["hs_frag"],data)
   mut messages=[]
   mut frag=session["hs_frag"]
   mut off=0
   while frag.len-off >= 4 {
      def n=((int(frag[off+1]) & 255) << 16) | ((int(frag[off+2]) & 255) << 8) | (int(frag[off+3]) & 255)
      if n > 1048576 { return {"ok":false,"error":NET_EOVERFLOW} }
      if frag.len-off < n+4 { break }
      mut one=[]
      mut i=off
      while i<off+n+4 {
         one=one.append(int(frag[i]) & 255)
         i+=1
      }
      messages=messages.append(one)
      off+=n+4
   }
   mut remain=[]
   mut i=off
   while i<frag.len {
      remain=remain.append(int(frag[i]) & 255)
      i+=1
   }
   session["hs_frag"]=remain
   {"ok":true,"messages":messages,"session":session}
}

fn _t_wipe(any secret) any {
   if !is_list(secret) { return secret }
   v_zeroize(secret)
}

fn _t_wipe_record_keys(dict session) {
   _=_t_wipe(session.get("client_key",[]))
   _=_t_wipe(session.get("server_key",[]))
   _=_t_wipe(session.get("client_iv",[]))
   _=_t_wipe(session.get("server_iv",[]))
}

fn tls13_zeroize(dict session) dict {
   _=_t_wipe(session.get("ephem_priv",[]))
   _=_t_wipe(session.get("hs_secret",[]))
   _=_t_wipe(session.get("c_hs_secret",[]))
   _=_t_wipe(session.get("s_hs_secret",[]))
   _=_t_wipe(session.get("master_secret",[]))
   _=_t_wipe(session.get("client_app_secret",[]))
   _=_t_wipe(session.get("server_app_secret",[]))
   _t_wipe_record_keys(session)
   session["transcript"]=[]
   session["hs_frag"]=[]
   session["plain_in"]=[]
   session["keys_active"]=false
   session["state"]=255
   session
}

fn tls13_close(int fd, dict session) dict {
   mut close_ok=true
   if fd>=0 && int(session.get("state",0))==7 && bool(session.get("keys_active",false)) {
      def alert=_t_send_encrypted(fd,session,21,[1,0])
      close_ok=alert.get("ok",false)
      session=alert.get("session",session)
   }
   if fd>=0 { close_socket(fd) }
   {"ok":close_ok,"session":tls13_zeroize(session)}
}

fn _t_send_bytes(int fd, list data) bool {
   if data.len==0 { return false }
   write_socket_all(fd,bytes_to_str(data))==data.len
}

fn _t_read_bytes(int fd, int n) list<int> {
   if n<0 || n>1048576 { return [] }
   def raw=read_socket_exact(fd,n)
   if raw.len!=n { return [] }
   str_to_bytes(raw)
}

fn _t_send_record(int fd, int typ, list body) bool {
   if body.len>65535 { return false }
   def hdr=[typ,3,3,(body.len>>8)&255,body.len&255]
   _t_send_bytes(fd,net_cat(hdr,body))
}

fn _t_read_record(int fd) dict {
   def hdr=_t_read_bytes(fd,5)
   if hdr.len!=5 { return {"ok":false,"error":NET_EBADRESP} }
   def n=((int(hdr[3])&255)<<8)|(int(hdr[4])&255)
   if n>TLS13_MAX_CIPHER { return {"ok":false,"error":NET_EOVERFLOW} }
   def body=_t_read_bytes(fd,n)
   if body.len!=n { return {"ok":false,"error":NET_EBADRESP} }
   {"ok":true,"type":int(hdr[0])&255,"record":net_cat(hdr,body),"body":body}
}

fn _t_handshake_error(int fd, dict session, int code) dict {
   def stage=to_str(session.get("stage","unknown"))
   close_socket(fd)
   ;; "closed" tells callers the fd is gone and the secrets are wiped, so they
   ;; must not close it again (a reused descriptor number would be hit).
   {"ok":false,"error":code,"stage":stage,"closed":true,"session":tls13_zeroize(session)}
}

fn _t_append_transcript(dict session, list raw) dict {
   session["transcript"]=net_cat(session["transcript"],raw)
   session
}

fn _t_send_encrypted(int fd, dict session, int content_type, list content) dict {
   def server_side=to_str(session.get("role","client"))=="server"
   def key=server_side?session["server_key"]:session["client_key"]
   def iv=server_side?session["server_iv"]:session["client_iv"]
   def enc=tls13_encrypt_record(int(session["suite"]),key,iv,
      int(session["seq_out"]),content_type,content)
   if !enc["ok"] { return {"ok":false,"error":int(enc["error"]),"session":session} }
   if !_t_send_bytes(fd,enc["record"]) { return {"ok":false,"error":NET_EBADRESP,"session":session} }
   session["seq_out"]=int(enc["next_seq"])
   {"ok":true,"session":session}
}

fn _t_recv_encrypted(int fd, dict session) dict {
   session["stage"]="decrypt_hs_record"
   def rec=_t_read_record(fd)
   if !rec["ok"] { return rec }
   if int(rec["type"])==20 && rec["body"]==[1] && int(session["state"])<7 { return {"ok":true,"skip":true,"session":session} }
   def server_side=to_str(session.get("role","client"))=="server"
   def key=server_side?session["client_key"]:session["server_key"]
   def iv=server_side?session["client_iv"]:session["server_iv"]
   def dec=tls13_decrypt_record(int(session["suite"]),key,iv,int(session["seq_in"]),rec["record"])
   if !dec["ok"] { return {"ok":false,"error":int(dec["error"])} }
   session["seq_in"]=int(dec["next_seq"])
   {"ok":true,"type":int(dec["type"]),"content":dec["content"],"session":session}
}

fn _t_server_message(int typ,list body) list<int> {
   mut raw=[typ]
   raw=net_put_u24(raw,body.len)
   net_cat(raw,body)
}

fn _t_server_hello(list random,list session_id,list key_share,int suite) list<int> {
   if random.len!=32 || session_id.len>32 || key_share.len!=32 { return [] }
   mut body=net_put_u16([],0x0303)
   body=net_cat(body,random)
   body=body.append(session_id.len)
   body=net_cat(body,session_id)
   body=net_put_u16(body,suite)
   body=body.append(0)
   mut extensions=[]
   extensions=net_put_u16(extensions,43)
   extensions=net_put_u16(extensions,2)
   extensions=net_put_u16(extensions,0x0304)
   mut share=net_put_u16([],29)
   share=net_put_u16(share,32)
   share=net_cat(share,key_share)
   extensions=net_put_u16(extensions,51)
   extensions=net_put_u16(extensions,share.len)
   extensions=net_cat(extensions,share)
   body=net_put_u16(body,extensions.len)
   body=net_cat(body,extensions)
   _t_server_message(2,body)
}

fn _t_server_encrypted_extensions(str alpn) list<int> {
   mut extensions=[]
   if alpn!="" {
      def name=_t_bytes(alpn)
      if name.len==0 || name.len>255 { return [] }
      mut value=net_put_u16([],name.len+1)
      value=value.append(name.len)
      value=net_cat(value,name)
      extensions=net_put_u16(extensions,16)
      extensions=net_put_u16(extensions,value.len)
      extensions=net_cat(extensions,value)
   }
   mut body=net_put_u16([],extensions.len)
   body=net_cat(body,extensions)
   _t_server_message(8,body)
}

fn _t_server_certificate(list cert_chain) list<int> {
   if cert_chain.len==0 || cert_chain.len>TLS13_MAX_CERTS { return [] }
   mut entries=[]
   mut i=0
   while i<cert_chain.len {
      def der=cert_chain.get(i,[])
      if !is_list(der) || der.len==0 || der.len>1048576 { return [] }
      entries=net_put_u24(entries,der.len)
      entries=net_cat(entries,der)
      entries=net_put_u16(entries,0)
      if entries.len>1048576 { return [] }
      i+=1
   }
   mut body=[0]
   body=net_put_u24(body,entries.len)
   body=net_cat(body,entries)
   _t_server_message(11,body)
}

fn _t_server_signature_scheme(dict pubkey, list offered) int {
   def alg=to_str(pubkey.get("alg",""))
   mut choices=[]
   if alg=="ed25519" { choices=[0x0807] }
   elif alg=="p256" { choices=[0x0403] }
   elif alg=="p384" { choices=[0x0503] }
   elif alg=="p521" { choices=[0x0603] }
   elif alg=="rsa" { choices=[0x0806,0x0805,0x0804] }
   elif alg=="rsa-pss" { choices=[0x080b,0x080a,0x0809] }
   mut i=0
   while i<choices.len {
      def candidate=int(choices.get(i,0))
      mut key_allows=true
      if alg=="rsa-pss" {
         def hash_name=candidate==0x0809?"sha256":(candidate==0x080a?"sha384":"sha512")
         def salt_len=candidate==0x0809?32:(candidate==0x080a?48:64)
         key_allows=_x_pss_key_allows(pubkey,hash_name,salt_len)
      }
      if key_allows && offered.contains(candidate) { return candidate }
      i+=1
   }
   0
}

fn tls13_server_handshake(int fd,list cert_chain,str private_key_pem,int scheme=0,
   str alpn_preference="none",int timeout_ms=10000,list suite_preference=[]) dict {
   "Perform a bounded TLS 1.3 server handshake using X25519 and EVP CertificateVerify signing. Scheme 0 selects from the leaf key and peer offer."
   mut session=tls13_new_session()
   session["role"]="server"
   session["stage"]="read_client_hello"
   if fd<0 || timeout_ms<1 || cert_chain.len==0 || cert_chain.len>TLS13_MAX_CERTS ||
      (scheme!=0 && scheme!=0x0403 && scheme!=0x0503 && scheme!=0x0603 && scheme!=0x0804 && scheme!=0x0805 && scheme!=0x0806 &&
       scheme!=0x0807 && scheme!=0x0809 && scheme!=0x080a && scheme!=0x080b) {
      return _t_handshake_error(fd,session,NET_EINVAL)
   }
   if !_t_secure_x25519_available() { return _t_handshake_error(fd,session,NET_EUNSUP) }
   if suite_preference.len==0 {
      suite_preference=[TLS13_AES_128_GCM_SHA256,TLS13_CHACHA20_POLY1305_SHA256,TLS13_AES_256_GCM_SHA384]
   }
   mut preference_index=0
   while preference_index<suite_preference.len {
      def candidate=int(suite_preference.get(preference_index,0))
      if candidate!=TLS13_AES_128_GCM_SHA256 && candidate!=TLS13_AES_256_GCM_SHA384 &&
         candidate!=TLS13_CHACHA20_POLY1305_SHA256 {
         return _t_handshake_error(fd,session,NET_EINVAL)
      }
      mut duplicate_index=0
      while duplicate_index<preference_index {
         if int(suite_preference.get(duplicate_index,0))==candidate {
            return _t_handshake_error(fd,session,NET_EINVAL)
         }
         duplicate_index+=1
      }
      preference_index+=1
   }
   if socket_set_timeout_ms(fd,timeout_ms)<0 { return _t_handshake_error(fd,session,NET_EPROTO) }
   mut client_hello=[]
   mut reads=0
   while client_hello.len==0 && reads<8 {
      def rec=_t_read_record(fd)
      if !rec.get("ok",false) { return _t_handshake_error(fd,session,int(rec.get("error",NET_EBADRESP))) }
      reads+=1
      if int(rec.get("type",0))==20 && rec.get("body",[])==[1] { continue }
      if int(rec.get("type",0))!=22 { return _t_handshake_error(fd,session,NET_EPROTO) }
      def fed=tls13_feed_bytes(session,rec.get("body",[]))
      if !fed.get("ok",false) || fed.get("messages",[]).len>1 { return _t_handshake_error(fd,session,NET_EBADRESP) }
      session=fed.get("session",session)
      if fed.get("messages",[]).len==1 { client_hello=fed.get("messages",[]).get(0) }
   }
   if client_hello.len==0 { return _t_handshake_error(fd,session,NET_EPROTO) }
   def ch=tls13_parse_client_hello(client_hello)
   if !ch.get("ok",false) || !ch.get("groups",[]).contains(29) ||
      (scheme!=0 && !ch.get("signature_algorithms",[]).contains(scheme)) {
      return _t_handshake_error(fd,session,NET_EPROTO)
   }
   mut suite=0
   preference_index=0
   while suite==0 && preference_index<suite_preference.len {
      def candidate=int(suite_preference.get(preference_index,0))
      if ch.get("cipher_suites",[]).contains(candidate) { suite=candidate }
      preference_index+=1
   }
   if suite==0 { return _t_handshake_error(fd,session,NET_EPROTO) }
   if alpn_preference=="none" { alpn_preference="" }
   if alpn_preference!="" && !ch.get("alpn",[]).contains(alpn_preference) {
      return _t_handshake_error(fd,session,NET_EPROTO)
   }
   mut parsed_chain=[]
   mut ci=0
   while ci<cert_chain.len {
      def parsed=x509_parse_der(cert_chain.get(ci,[]))
      if !parsed.get("ok",false) { return _t_handshake_error(fd,session,NET_EPROTO) }
      parsed_chain=parsed_chain.append(parsed)
      ci+=1
   }
   mut selected_scheme=scheme
   if selected_scheme==0 {
      selected_scheme=_t_server_signature_scheme(parsed_chain.get(0,{}).get("pubkey",{}),ch.get("signature_algorithms",[]))
      if selected_scheme==0 { return _t_handshake_error(fd,session,NET_EPROTO) }
   }
   def cert_msg=_t_server_certificate(cert_chain)
   if cert_msg.len==0 { return _t_handshake_error(fd,session,NET_EOVERFLOW) }
   mut server_raw_priv=tls13_random_bytes(32)
   def server_random=tls13_random_bytes(32)
   if server_raw_priv.len!=32 || server_random.len!=32 {
      _=_t_wipe(server_raw_priv)
      return _t_handshake_error(fd,session,NET_EPROTO)
   }
   mut server_priv=x25519_clamp(server_raw_priv)
   _=_t_wipe(server_raw_priv)
   def server_share=x25519_public_key(server_priv)
   def shared=x25519_derive_shared(server_priv,ch.get("key_share",[]))
   _=_t_wipe(server_priv)
   if server_share.len!=32 || shared.len!=32 { _=_t_wipe(shared) return _t_handshake_error(fd,session,NET_EPROTO) }
   def server_hello=_t_server_hello(server_random,ch.get("session_id",[]),server_share,suite)
   if server_hello.len==0 || !_t_send_record(fd,22,server_hello) {
      _=_t_wipe(shared)
      return _t_handshake_error(fd,session,NET_EBADRESP)
   }
   session["suite"]=suite
   session["transcript"]=net_cat(client_hello,server_hello)
   def hskeys=tls13_derive_handshake_keys(suite,shared,_t_hash(suite,session["transcript"]))
   _=_t_wipe(shared)
   if !hskeys.get("ok",false) { return _t_handshake_error(fd,session,NET_EPROTO) }
   _=_t_wipe(hskeys["early_secret"])
   session["hs_secret"]=hskeys["handshake_secret"]
   session["c_hs_secret"]=hskeys["client_hs_secret"]
   session["s_hs_secret"]=hskeys["server_hs_secret"]
   session["client_key"]=hskeys["client_key"]
   session["client_iv"]=hskeys["client_iv"]
   session["server_key"]=hskeys["server_key"]
   session["server_iv"]=hskeys["server_iv"]
   session["seq_in"]=0
   session["seq_out"]=0
   session["keys_active"]=true
   def ee_msg=_t_server_encrypted_extensions(alpn_preference)
   if ee_msg.len==0 { return _t_handshake_error(fd,session,NET_EPROTO) }
   def cv_hash=_t_hash(suite,net_cat(session["transcript"],net_cat(ee_msg,cert_msg)))
   def cv=tls13_sign_certificate_verify(private_key_pem,selected_scheme,cv_hash)
   def list cv_sig = cv.get("signature",[])
   def leaf_cert=parsed_chain.get(0,{})
   def local_verify=cv.get("ok",false) && tls13_verify_certificate_verify(leaf_cert,selected_scheme,cv_hash,cv_sig)
   if !local_verify {
      return _t_handshake_error(fd,session,NET_EPROTO)
   }
   mut cv_body=net_put_u16([],selected_scheme)
   cv_body=net_put_u16(cv_body,cv_sig.len)
   cv_body=net_cat(cv_body,cv_sig)
   def cv_msg=_t_server_message(15,cv_body)
   def before_finished=net_cat(session["transcript"],net_cat(ee_msg,net_cat(cert_msg,cv_msg)))
   def verify_data=tls13_finished_data(suite,session["s_hs_secret"],_t_hash(suite,before_finished))
   mut finished_body=verify_data
   def finished_msg=_t_server_message(20,finished_body)
   def flight=net_cat(ee_msg,net_cat(cert_msg,net_cat(cv_msg,finished_msg)))
   mut off=0
   while off<flight.len {
      def n=min(TLS13_MAX_PLAIN,flight.len-off)
      def sent=_t_send_encrypted(fd,session,22,_t_take(flight,off,n))
      if !sent.get("ok",false) { return _t_handshake_error(fd,sent.get("session",session),int(sent.get("error",NET_EBADRESP))) }
      session=sent.get("session",session)
      off+=n
   }
   session["transcript"]=net_cat(before_finished,finished_msg)
   def app_transcript_hash=_t_hash(suite,session["transcript"])
   session["stage"]="wait_client_finished"
   mut client_finished=[]
   mut finish_reads=0
   while client_finished.len==0 && finish_reads<8 {
      def dec=_t_recv_encrypted(fd,session)
      if !dec.get("ok",false) { return _t_handshake_error(fd,session,int(dec.get("error",NET_EPROTO))) }
      session=dec.get("session",session)
      finish_reads+=1
      if dec.get("skip",false) { continue }
      if int(dec.get("type",0))!=22 { return _t_handshake_error(fd,session,NET_EPROTO) }
      def fed=tls13_feed_bytes(session,dec.get("content",[]))
      if !fed.get("ok",false) || fed.get("messages",[]).len>1 { return _t_handshake_error(fd,session,NET_EPROTO) }
      session=fed.get("session",session)
      if fed.get("messages",[]).len==1 { client_finished=fed.get("messages",[]).get(0) }
   }
   if client_finished.len==0 { return _t_handshake_error(fd,session,NET_EPROTO) }
   def fin_hs=tls13_handshake_message(client_finished)
   def fin=tls13_parse_finished(fin_hs.get("body",[]),suite)
   if !fin_hs.get("ok",false) || int(fin_hs.get("type",0))!=20 || !fin.get("ok",false) ||
      !tls13_verify_finished(suite,session["c_hs_secret"],_t_hash(suite,session["transcript"]),fin.get("verify_data",[])) {
      return _t_handshake_error(fd,session,NET_EPROTO)
   }
   session=_t_append_transcript(session,client_finished)
   def app=tls13_derive_application_keys(suite,session["hs_secret"],session["c_hs_secret"],session["s_hs_secret"],
      app_transcript_hash)
   if !app.get("ok",false) { return _t_handshake_error(fd,session,NET_EPROTO) }
   _t_wipe_record_keys(session)
   session["client_app_secret"]=app["client_app_secret"]
   session["server_app_secret"]=app["server_app_secret"]
   session["client_key"]=app["client_key"]
   session["client_iv"]=app["client_iv"]
   session["server_key"]=app["server_key"]
   session["server_iv"]=app["server_iv"]
   session["master_secret"]=app["master_secret"]
   session["seq_in"]=0
   session["seq_out"]=0
   session["alpn"]=alpn_preference
   session["signature_scheme"]=selected_scheme
   session["state"]=7
   session["stage"]="connected"
   _=_t_wipe(session["hs_secret"])
   _=_t_wipe(session["c_hs_secret"])
   _=_t_wipe(session["s_hs_secret"])
   {"ok":true,"session":session,"alpn":alpn_preference,"suite":suite,"peer":ch.get("sni","")}
}

fn _t_normalize_roots(list roots) dict {
   mut normalized=[]
   mut i=0
   while i<roots.len {
      def root=roots.get(i)
      if is_dict(root) {
         if !root.get("ok",false) { return {"ok":false,"error":NET_EPROTO} }
         normalized=normalized.append(root)
      } elif is_list(root) {
         def parsed=x509_parse_der(root)
         if !parsed.get("ok",false) { return {"ok":false,"error":NET_EPROTO} }
         normalized=normalized.append(parsed)
      } else { return {"ok":false,"error":NET_EPROTO} }
      i+=1
   }
   {"ok":true,"roots":normalized}
}

fn tls13_client_handshake(int fd, str host, list roots=[], str alpn_preference="h2", int timeout_ms=10000) dict {
   "Perform a verified TLS 1.3 client handshake on an already-connected TCP socket."
   if fd<0 || host.len==0 { return {"ok":false,"error":NET_EINVAL} }
   if !_t_secure_x25519_available() { return _t_handshake_error(fd,tls13_new_session(),NET_EUNSUP) }
   def normalized_roots=_t_normalize_roots(roots)
   if !normalized_roots.get("ok",false) { return {"ok":false,"error":int(normalized_roots.get("error",NET_EPROTO))} }
   roots=normalized_roots.get("roots",[])
   mut session=tls13_new_session()
   def client_session_id=[]
   if socket_set_timeout_ms(fd,timeout_ms)<0 { return _t_handshake_error(fd,session,NET_EPROTO) }
   def random=tls13_random_bytes(32)
   mut raw_priv=tls13_random_bytes(32)
   if random.len!=32 || raw_priv.len!=32 {
      _=_t_wipe(raw_priv)
      return _t_handshake_error(fd,session,NET_EPROTO)
   }
   mut priv=x25519_clamp(raw_priv)
   _=_t_wipe(raw_priv)
   def pub=x25519_public_key(priv)
   if priv.len!=32 || pub.len!=32 {
      _=_t_wipe(priv)
      _=_t_wipe(raw_priv)
      return _t_handshake_error(fd,session,NET_EPROTO)
   }
   def ch=tls13_client_hello(host,random,pub,client_session_id,alpn_preference)
   session["ephem_priv"]=priv
   session["transcript"]=ch
   def start_state=tls13_state_accept(session,1)
   if !start_state["ok"] { return _t_handshake_error(fd,session,NET_EPROTO) }
   session=start_state["session"]
   session["stage"]="wait_server_hello"
   if !_t_send_record(fd,22,ch) { return _t_handshake_error(fd,session,NET_EBADRESP) }
   mut shmsg=[]
   mut attempts=0
   while shmsg.len==0 && attempts<8 {
      def rec=_t_read_record(fd)
      if !rec["ok"] { return _t_handshake_error(fd,session,int(rec["error"])) }
      if int(rec["type"])==20 && rec["body"]==[1] { attempts+=1 }
      elif int(rec["type"])==22 {
         def feed=tls13_feed_bytes(session,rec["body"])
         if !feed["ok"] || feed["messages"].len==0 { return _t_handshake_error(fd,session,NET_EBADRESP) }
         session=feed["session"]
         shmsg=feed["messages"].get(0)
      } else { return _t_handshake_error(fd,session,NET_EPROTO) }
   }
   if shmsg.len==0 { return _t_handshake_error(fd,session,NET_EPROTO) }
   session["stage"]="parse_server_hello"
   def sh=tls13_handshake_message(shmsg)
   if !sh["ok"] || int(sh["type"])!=2 { return _t_handshake_error(fd,session,NET_EPROTO) }
   mut shv=tls13_parse_server_hello(sh["body"])
   if !shv["ok"] { session["stage"]="server_hello_parse_invalid" return _t_handshake_error(fd,session,NET_EPROTO) }
   if !_t_session_id_echo_ok(shv,client_session_id) { session["stage"]="server_hello_session_id_mismatch" return _t_handshake_error(fd,session,NET_EPROTO) }
   mut p256_retry=false
   mut retry_suite=0
   if shv["hrr"] {
      if session["hrr_seen"] || int(shv["group"])!=23 { return _t_handshake_error(fd,session,NET_EPROTO) }
      _=_t_wipe(priv)
      retry_suite=int(shv["suite"])
      session["hrr_seen"]=true
      session["transcript"]=tls13_hrr_transcript(int(shv["suite"]),ch,shmsg)
      def kp=_t_p256_keypair()
      if !kp["ok"] { return _t_handshake_error(fd,session,NET_EPROTO) }
      session["ephem_priv"]=kp["private"]
      def ch2=tls13_client_hello(host,random,kp["public"],client_session_id,alpn_preference,23)
      if ch2.len==0 || !_t_send_record(fd,22,ch2) { return _t_handshake_error(fd,session,NET_EBADRESP) }
      session=_t_append_transcript(session,ch2)
      mut retry_msg=[]
      mut retry_reads=0
      while retry_msg.len==0 && retry_reads<8 {
         def rec=_t_read_record(fd)
         if !rec["ok"] { return _t_handshake_error(fd,session,int(rec["error"])) }
         if int(rec["type"])==20 && rec["body"]==[1] { retry_reads+=1 }
         elif int(rec["type"])==22 {
            def feed=tls13_feed_bytes(session,rec["body"])
            if !feed["ok"] || feed["messages"].len==0 { return _t_handshake_error(fd,session,NET_EBADRESP) }
            session=feed["session"]
            retry_msg=feed["messages"].get(0)
         } else { return _t_handshake_error(fd,session,NET_EPROTO) }
      }
      if retry_msg.len==0 { return _t_handshake_error(fd,session,NET_EPROTO) }
      session["stage"]="parse_retry_server_hello"
      def retry_hs=tls13_handshake_message(retry_msg)
      if !retry_hs["ok"] || int(retry_hs["type"])!=2 { return _t_handshake_error(fd,session,NET_EPROTO) }
      shmsg=retry_msg
      sh=tls13_handshake_message(shmsg)
      shv=tls13_parse_server_hello(sh["body"])
      if !shv["ok"] || shv["hrr"] || int(shv["group"])!=23 || int(shv["suite"])!=retry_suite {
         return _t_handshake_error(fd,session,NET_EPROTO)
      }
      if !_t_session_id_echo_ok(shv,client_session_id) { return _t_handshake_error(fd,session,NET_EPROTO) }
      p256_retry=true
   }
   def suite=int(shv["suite"])
   if shv["hrr"] { return _t_handshake_error(fd,session,NET_EPROTO) }
   session["stage"]="derive_shared_secret"
   def shared=p256_retry ? _t_p256_shared(session["ephem_priv"],shv["key_share"]) : x25519_derive_shared(priv,shv["key_share"])
   _=_t_wipe(priv)
   _=_t_wipe(session["ephem_priv"])
   if shared.len!=32 { return _t_handshake_error(fd,session,NET_EPROTO) }
   session["suite"]=suite
   session=_t_append_transcript(session,shmsg)
   session["stage"]="derive_handshake_keys"
   def hskeys=tls13_derive_handshake_keys(suite,shared,_t_hash(suite,session["transcript"]))
   _=_t_wipe(shared)
   if !hskeys["ok"] { return _t_handshake_error(fd,session,NET_EPROTO) }
   _=_t_wipe(hskeys["early_secret"])
   session["hs_secret"]=hskeys["handshake_secret"]
   session["c_hs_secret"]=hskeys["client_hs_secret"]
   session["s_hs_secret"]=hskeys["server_hs_secret"]
   session["client_key"]=hskeys["client_key"]
   session["client_iv"]=hskeys["client_iv"]
   session["server_key"]=hskeys["server_key"]
   session["server_iv"]=hskeys["server_iv"]
   session["seq_in"]=0
   session["seq_out"]=0
   session["keys_active"]=true
   def server_hello_state=tls13_state_accept(session,2)
   if !server_hello_state["ok"] { return _t_handshake_error(fd,session,NET_EPROTO) }
   session=server_hello_state["session"]
   session["stage"]="wait_encrypted_flight"
   mut got_ee=false
   mut got_cert=false
   mut got_cv=false
   mut got_finished=false
   mut cert_requested=false
   mut alpn=""
   mut chain=[]
   mut leaf={"ok":false}
   mut records=0
   while !got_finished && records<32 {
      def dec=_t_recv_encrypted(fd,session)
      if !dec["ok"] { return _t_handshake_error(fd,session,int(dec["error"])) }
      session=dec["session"]
      records+=1
      if dec.get("skip",false) { continue }
      if int(dec["type"])!=22 { return _t_handshake_error(fd,session,NET_EPROTO) }
      def fed=tls13_feed_bytes(session,dec["content"])
      if !fed["ok"] { return _t_handshake_error(fd,session,int(fed["error"])) }
      session=fed["session"]
      mut j=0
      while j<fed["messages"].len && !got_finished {
         def msg=fed["messages"].get(j)
         def m=tls13_handshake_message(msg)
         if !m["ok"] { return _t_handshake_error(fd,session,NET_EBADRESP) }
         def mt=int(m["type"])
         session["stage"]="handshake_"+to_str(mt)
         if mt==8 && !got_ee {
            def ee=tls13_parse_encrypted_extensions(m["body"])
            if !ee["ok"] { return _t_handshake_error(fd,session,NET_EPROTO) }
            alpn=to_str(ee["alpn"])
            if alpn_preference=="none" {
               if alpn!="" { return _t_handshake_error(fd,session,NET_EPROTO) }
            } else {
               ;; RFC 7301 section 3.2: the server must pick a protocol we
               ;; offered. A server without ALPN support omits the extension,
               ;; which is HTTP/1.1 when HTTP/1.1 was on offer.
               def offer_h1=alpn_preference!="h2" && alpn_preference!="h3"
               def offer_h2=alpn_preference!="http/1.1" && alpn_preference!="h3"
               if alpn=="" && offer_h1 { alpn="http/1.1" }
               if !((alpn=="h2" && offer_h2) || (alpn=="http/1.1" && offer_h1)) {
                  return _t_handshake_error(fd,session,NET_EPROTO)
               }
            }
            got_ee=true
         } elif mt==13 && got_ee && !got_cert {
            cert_requested=true
         } elif mt==11 && got_ee && !got_cert {
            session["stage"]="parse_certificate_message"
            def cp=tls13_parse_certificate(m["body"])
            if !cp["ok"] || cp["certificates"].len==0 || cp["certificates"].len>8 { return _t_handshake_error(fd,session,NET_EPROTO) }
            mut k=0
            while k<cp["certificates"].len {
               session["stage"]="parse_certificate_der_"+to_str(k)
               def parsed_cert=x509_parse_der(cp["certificates"].get(k))
               if !parsed_cert.get("ok",false) { return _t_handshake_error(fd,session,NET_EPROTO) }
               if k==0 { leaf=parsed_cert }
               chain=chain.append(parsed_cert)
               k+=1
            }
            session["stage"]="verify_chain"
            ;; Empty `roots` selects the cached, indexed system store.
            def verified=x509_verify_chain_with_roots(chain,roots,host,0,"tls_server")
            if !verified["ok"] { return _t_handshake_error(fd,session,int(verified["error"])) }
            got_cert=true
         } elif mt==15 && got_cert && !got_cv {
            session["stage"]="verify_certificate_verify"
            def cv=tls13_parse_certificate_verify(m["body"])
            def cvok=cv["ok"] && tls13_verify_certificate_verify(leaf,int(cv["scheme"]),_t_hash(suite,session["transcript"]),cv["signature"])
            if !cvok {
               return _t_handshake_error(fd,session,NET_EPROTO)
            }
            got_cv=true
         } elif mt==20 && got_cert && got_cv {
            session["stage"]="verify_server_finished"
            def fin=tls13_parse_finished(m["body"],suite)
            if !fin["ok"] || !tls13_verify_finished(suite,session["s_hs_secret"],_t_hash(suite,session["transcript"]),fin["verify_data"]) {
               return _t_handshake_error(fd,session,NET_EPROTO)
            }
            got_finished=true
         } else { return _t_handshake_error(fd,session,NET_EPROTO) }
         def next_state=tls13_state_accept(session,mt)
         if !next_state["ok"] { return _t_handshake_error(fd,session,NET_EPROTO) }
         session=next_state["session"]
         session=_t_append_transcript(session,msg)
         j+=1
      }
   }
   if !got_ee || !got_cert || !got_cv || !got_finished { return _t_handshake_error(fd,session,NET_EPROTO) }
   def app_transcript_hash=_t_hash(suite,session["transcript"])
   if cert_requested {
      def cert_msg=[11,0,0,4,0,0,0,0]
      def sentcert=_t_send_encrypted(fd,session,22,cert_msg)
      if !sentcert["ok"] { return _t_handshake_error(fd,session,int(sentcert["error"])) }
      session=sentcert["session"]
      session=_t_append_transcript(session,cert_msg)
   }
   def client_fin=tls13_finished_data(suite,session["c_hs_secret"],_t_hash(suite,session["transcript"]))
   mut finmsg=[20]
   finmsg=net_put_u24(finmsg,client_fin.len)
   finmsg=net_cat(finmsg,client_fin)
   def sentfin=_t_send_encrypted(fd,session,22,finmsg)
   if !sentfin["ok"] { return _t_handshake_error(fd,session,int(sentfin["error"])) }
   session=sentfin["session"]
   session=_t_append_transcript(session,finmsg)
   def app=tls13_derive_application_keys(suite,session["hs_secret"],session["c_hs_secret"],session["s_hs_secret"],app_transcript_hash)
   if !app["ok"] { return _t_handshake_error(fd,session,NET_EPROTO) }
   _t_wipe_record_keys(session)
   session["client_app_secret"]=app["client_app_secret"]
   session["server_app_secret"]=app["server_app_secret"]
   session["client_key"]=app["client_key"]
   session["client_iv"]=app["client_iv"]
   session["server_key"]=app["server_key"]
   session["server_iv"]=app["server_iv"]
   session["seq_in"]=0
   session["seq_out"]=0
   session["master_secret"]=app["master_secret"]
   _=_t_wipe(session["hs_secret"])
   _=_t_wipe(session["c_hs_secret"])
   _=_t_wipe(session["s_hs_secret"])
   session["state"]=7
   session["alpn"]=alpn
   session["stage"]="connected"
   {"ok":true,"session":session,"alpn":alpn,"suite":suite,"peer":leaf}
}

fn tls13_write_application(int fd, dict session, list plaintext, int content_type=23) dict {
   if int(session["state"])!=7 { return _t_handshake_error(fd,session,NET_EPROTO) }
   def sent=_t_send_encrypted(fd,session,content_type,plaintext)
   if !sent["ok"] { return _t_handshake_error(fd,sent.get("session",session),int(sent.get("error",NET_EBADRESP))) }
   sent
}

fn tls13_read_application(int fd, dict session) dict {
   if int(session["state"])!=7 { return _t_handshake_error(fd,session,NET_EPROTO) }
   def rec=_t_read_record(fd)
   if !rec["ok"] { return _t_handshake_error(fd,session,int(rec["error"])) }
   def server_side=to_str(session.get("role","client"))=="server"
   def key=server_side?session["client_key"]:session["server_key"]
   def iv=server_side?session["client_iv"]:session["server_iv"]
   def dec=tls13_decrypt_record(int(session["suite"]),key,iv,int(session["seq_in"]),rec["record"])
   if !dec["ok"] { return _t_handshake_error(fd,session,int(dec["error"])) }
   session["seq_in"]=int(dec["next_seq"])
   def content=dec["content"]
   if int(dec["type"])==22 {
      ;; After Finished, the only post-handshake message supported here is
      ;; KeyUpdate. Do not leak arbitrary handshake bytes to the application.
      if content.len!=5 || (int(content[0])&255)!=24 {
         return _t_handshake_error(fd,session,NET_EPROTO)
      }
      def upd=tls13_key_update(fd,session,content)
      if !upd["ok"] { return _t_handshake_error(fd,session,int(upd["error"])) }
      ;; A KeyUpdate carries no application data; report it as an empty
      ;; handshake record so callers keep reading.
      return {"ok":true,"type":22,"content":[],"key_update":true,"session":upd["session"]}
   }
   if int(dec["type"])==21 {
      if content.len==2 && (int(content[1])&255)==0 {
         return {"ok":true,"type":21,"content":[],"closed":true,"session":session}
      }
      return _t_handshake_error(fd,session,NET_EPROTO)
   }
   if int(dec["type"])!=23 { return _t_handshake_error(fd,session,NET_EPROTO) }
   {"ok":true,"type":int(dec["type"]),"content":content,"session":session}
}

;; RFC 8446 section 4.6.3: step a traffic secret and its record keys.
fn _t_next_traffic(int suite, list secret) dict {
   def hlen=tls13_hash_len(suite)
   def next=tls13_expand_label(suite,secret,"traffic upd",[],hlen)
   def key_len=suite==TLS13_AES_128_GCM_SHA256 ? 16 : 32
   {"secret":next,"key":tls13_expand_label(suite,next,"key",[],key_len),
      "iv":tls13_expand_label(suite,next,"iv",[],12)}
}

;; Handle a peer KeyUpdate (handshake type 24). The server's keys step and its
;; sequence restarts. When the peer sets update_requested, answer with our own
;; KeyUpdate(update_not_requested) under the current keys, then step ours.
fn tls13_key_update(int fd, dict session, list message) dict {
   "Apply a received TLS 1.3 KeyUpdate message to `session` (RFC 8446 4.6.3)."
   if message.len!=5 || (int(message[0])&255)!=24 || net_be24(message,1)!=1 {
      return {"ok":false,"error":NET_EPROTO}
   }
   def request=int(message[4])&255
   if request>1 { return {"ok":false,"error":NET_EPROTO} }
   def suite=int(session["suite"])
   def server_side=to_str(session.get("role","client"))=="server"
   def updates_in=int(session.get("key_updates_in",0))
   def updates_out=int(session.get("key_updates_out",0))
   if updates_in<0 || updates_out<0 || updates_in>=TLS13_MAX_KEY_UPDATES ||
      (request==1 && updates_out>=TLS13_MAX_KEY_UPDATES) {
      return {"ok":false,"error":NET_EPROTO}
   }
   def in_secret_key=server_side?"client_app_secret":"server_app_secret"
   def in_key=server_side?"client_key":"server_key"
   def in_iv=server_side?"client_iv":"server_iv"
   def old_in=session.get(in_secret_key,[])
   if old_in.len!=tls13_hash_len(suite) { return {"ok":false,"error":NET_EPROTO} }
   def stepped_in=_t_next_traffic(suite,old_in)
   _=_t_wipe(old_in)
   _=_t_wipe(session.get(in_key,[]))
   _=_t_wipe(session.get(in_iv,[]))
   session[in_secret_key]=stepped_in["secret"]
   session[in_key]=stepped_in["key"]
   session[in_iv]=stepped_in["iv"]
   session["seq_in"]=0
   session["key_updates_in"]=updates_in+1
   if request==1 {
      def sent=_t_send_encrypted(fd,session,22,[24,0,0,1,0])
      if !sent["ok"] { return {"ok":false,"error":int(sent.get("error",NET_EPROTO))} }
      session=sent["session"]
      def out_secret_key=server_side?"server_app_secret":"client_app_secret"
      def out_key=server_side?"server_key":"client_key"
      def out_iv=server_side?"server_iv":"client_iv"
      def old_out=session.get(out_secret_key,[])
      def stepped_out=_t_next_traffic(suite,old_out)
      _=_t_wipe(old_out)
      _=_t_wipe(session.get(out_key,[]))
      _=_t_wipe(session.get(out_iv,[]))
      session[out_secret_key]=stepped_out["secret"]
      session[out_key]=stepped_out["key"]
      session[out_iv]=stepped_out["iv"]
      session["seq_out"]=0
      session["key_updates_out"]=updates_out+1
   }
   {"ok":true,"error":NET_OK,"session":session}
}
