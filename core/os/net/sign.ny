;; TLS 1.3 CertificateVerify private-key signing.
;; Ed25519 uses Ny's fixed-limb signer; ECDSA and RSA-PSS use OpenSSL EVP.
;; Private key material is supplied as unencrypted PEM.
module core.os.net.sign(tls13_private_key_sign, tls13_signing_available)

use core
use core.math.bin (zero_list)
use core.math.public_key.ecc.edwards (ed25519_sign_ct)
use core.str (find)

#linux {
   #link "crypto"
   extern "crypto" {
      fn _tls_sign_bio_new(ptr data, i32 len) ptr as "BIO_new_mem_buf"
      fn _tls_sign_bio_free(ptr bio) i32 as "BIO_free"
      fn _tls_sign_pem_read(ptr bio, ptr out, ptr cb, ptr user) ptr as "PEM_read_bio_PrivateKey"
      fn _tls_sign_pkey_free(ptr key) as "EVP_PKEY_free"
      fn _tls_sign_pkey_type(ptr key) i32 as "EVP_PKEY_get_id"
      fn _tls_sign_pkey_bits(ptr key) i32 as "EVP_PKEY_get_bits"
      fn _tls_sign_group_name(ptr key, ptr name, u64 name_len, ptr out_len) i32 as "EVP_PKEY_get_group_name"
      fn _tls_sign_md_ctx_new() ptr as "EVP_MD_CTX_new"
      fn _tls_sign_md_ctx_free(ptr ctx) as "EVP_MD_CTX_free"
      fn _tls_sign_sha256() ptr as "EVP_sha256"
      fn _tls_sign_sha384() ptr as "EVP_sha384"
      fn _tls_sign_sha512() ptr as "EVP_sha512"
      fn _tls_sign_init(ptr ctx, ptr pctx_out, ptr md, ptr engine, ptr key) i32 as "EVP_DigestSignInit"
      fn _tls_sign_once(ptr ctx, ptr sig, ptr sig_len, ptr data, u64 data_len) i32 as "EVP_DigestSign"
      fn _tls_sign_rsa_padding(ptr pctx, i32 padding) i32 as "EVP_PKEY_CTX_set_rsa_padding"
      fn _tls_sign_rsa_saltlen(ptr pctx, i32 salt_len) i32 as "EVP_PKEY_CTX_set_rsa_pss_saltlen"
      fn _tls_sign_rsa_mgf1(ptr pctx, ptr md) i32 as "EVP_PKEY_CTX_set_rsa_mgf1_md"
   }
} #endif

fn tls13_signing_available() bool {
   #linux { return true }
   false
}

fn _tls_der_tlv(list der, int pos, int limit) dict {
   "Read one canonical, bounded DER TLV; reject indefinite and non-minimal lengths."
   if pos<0 || limit>der.len || pos+2>limit { return {"ok":false} }
   def tag=int(der[pos])&255
   if (tag&31)==31 { return {"ok":false} }
   def first=int(der[pos+1])&255
   mut length=0
   mut header=2
   if first<128 { length=first }
   else {
      def count=first&127
      if count<1 || count>4 || pos+2+count>limit || (int(der[pos+2])&255)==0 { return {"ok":false} }
      mut i=0
      while i<count { length=(length<<8)|(int(der[pos+2+i])&255) i+=1 }
      if length<128 { return {"ok":false} }
      header+=count
   }
   def start=pos+header
   if length<0 || start>limit || length>limit-start { return {"ok":false} }
   {"ok":true,"tag":tag,"start":start,"end":start+length,"next":start+length,"len":length}
}

fn _tls_b64_value(int c) int {
   if c>=65 && c<=90 { return c-65 }
   if c>=97 && c<=122 { return c-97+26 }
   if c>=48 && c<=57 { return c-48+52 }
   if c==43 { return 62 }
   if c==47 { return 63 }
   -1
}

fn _tls_wipe_bytes(list bytes) list<int> {
   mut i=0
   while i<bytes.len { bytes[i]=0 i+=1 }
   bytes
}

fn _tls_ed25519_seed(str pem) list<int> {
   "Extract one PKCS#8 Ed25519 seed without making an unzeroized PEM copy."
   if pem.len<64 || pem.len>1048576 { return [] }
   def begin="-----BEGIN " + "PRIVATE KEY-----"
   def finish="-----END " + "PRIVATE KEY-----"
   def end_start=find(pem,finish)
   if end_start<=begin.len || find(pem,begin)!=0 { return [] }
   mut tail=end_start+finish.len
   while tail<pem.len && (load8(pem,tail)==10 || load8(pem,tail)==13) { tail+=1 }
   if tail!=pem.len { return [] }
   mut body_start=begin.len
   if load8(pem,body_start)==13 { body_start+=1 }
   if load8(pem,body_start)!=10 || (load8(pem,end_start-1)!=10 && load8(pem,end_start-1)!=13) { return [] }
   ;; Decode directly from the supplied PEM. Only DER is copied, then wiped.
   mut der=zero_list((end_start-body_start)/4*3+3)
   mut der_len=0
   mut q0=-1
   mut q1=-1
   mut q2=-1
   mut q3=-1
   mut padded=false
   mut i=body_start+1
   while i<end_start {
      def c=load8(pem,i)
      if c==10 || c==13 { i+=1 continue }
      if padded { _=_tls_wipe_bytes(der) return [] }
      def v=_tls_b64_value(c)
      if c==61 { v=-2 }
      if v<0 && v!=-2 { _=_tls_wipe_bytes(der) return [] }
      if q0<0 { q0=v }
      elif q1<0 { q1=v }
      elif q2<0 { q2=v }
      else { q3=v }
      if q3!=-1 {
         if q0<0 || q1<0 || q0==-2 || q1==-2 || (q2==-2 && q3!=-2) ||
            (q2==-2 && (q1&15)!=0) || (q3==-2 && q2>=0 && (q2&3)!=0) {
            _=_tls_wipe_bytes(der)
            return []
         }
         der[der_len]=((q0<<2)|(q1>>4))&255
         der_len+=1
         if q2>=0 { der[der_len]=((q1<<4)|(q2>>2))&255 der_len+=1 }
         if q3>=0 { der[der_len]=((q2<<6)|q3)&255 der_len+=1 }
         padded=q2==-2 || q3==-2
         q0=-1 q1=-1 q2=-1 q3=-1
      }
      i+=1
   }
   if q0!=-1 || der_len==0 { _=_tls_wipe_bytes(der) return [] }
   mut exact_der=zero_list(der_len)
   i=0
   while i<der_len { exact_der[i]=der[i] i+=1 }
   _=_tls_wipe_bytes(der)
   def seed=_tls_ed25519_seed_der(exact_der)
   _=_tls_wipe_bytes(exact_der)
   seed
}

fn _tls_ed25519_seed_der(list der) list<int> {
   if der.len<48 || der.len>65536 { return [] }
   def outer=_tls_der_tlv(der,0,der.len)
   if !outer.get("ok",false) || int(outer.get("tag",0))!=0x30 || int(outer.get("next",-1))!=der.len { return [] }
   def seq_end=int(outer.get("end",0))
   mut pos=int(outer.get("start",0))
   def version=_tls_der_tlv(der,pos,seq_end)
   if !version.get("ok",false) || int(version.get("tag",0))!=2 ||
      int(version.get("len",0))!=1 || int(der[int(version.get("start",0))])!=0 { return [] }
   pos=int(version.get("next",0))
   def algorithm=_tls_der_tlv(der,pos,seq_end)
   if !algorithm.get("ok",false) || int(algorithm.get("tag",0))!=0x30 { return [] }
   def oid=_tls_der_tlv(der,int(algorithm.get("start",0)),int(algorithm.get("end",0)))
   if !oid.get("ok",false) || int(oid.get("tag",0))!=6 || int(oid.get("len",0))!=3 ||
      int(der[int(oid.get("start",0))])!=0x2b || int(der[int(oid.get("start",0))+1])!=0x65 ||
      int(der[int(oid.get("start",0))+2])!=0x70 || int(oid.get("next",0))!=int(algorithm.get("end",-1)) { return [] }
   pos=int(algorithm.get("next",0))
   def private_octets=_tls_der_tlv(der,pos,seq_end)
   if !private_octets.get("ok",false) || int(private_octets.get("tag",0))!=4 ||
      int(private_octets.get("next",-1))!=seq_end { return [] }
   def seed_octets=_tls_der_tlv(der,int(private_octets.get("start",0)),int(private_octets.get("end",0)))
   if !seed_octets.get("ok",false) || int(seed_octets.get("tag",0))!=4 ||
      int(seed_octets.get("len",0))!=32 || int(seed_octets.get("next",-1))!=int(private_octets.get("end",-2)) { return [] }
   mut seed=zero_list(32)
   mut i=0
   while i<32 {
      seed[i]=int(der[int(seed_octets.get("start",0))+i])&255
      i+=1
   }
   seed
}

;; TLS 1.3 CertificateVerify schemes: ecdsa_secp256r1_sha256 (0x0403),
;; ecdsa_secp384r1_sha384 (0x0503), ecdsa_secp521r1_sha512 (0x0603), rsa_pss_rsae_sha256/384/512
;; (0x0804/0805/0806), rsa_pss_pss_sha256/384/512 (0x0809/080a/080b),
;; and ed25519 (0x0807). PEM input must be an unencrypted PKCS#8 or
;; algorithm-specific private key. The caller retains responsibility for
;; securely loading and storing it.
fn tls13_private_key_sign(str private_key_pem, list message, int scheme) dict {
   if private_key_pem.len<64 || private_key_pem.len>1048576 || message.len>16777216 {
      return {"ok":false,"error":"invalid signing input"}
   }
   if scheme!=0x0403 && scheme!=0x0503 && scheme!=0x0603 && scheme!=0x0804 && scheme!=0x0805 && scheme!=0x0806 &&
      scheme!=0x0807 && scheme!=0x0809 && scheme!=0x080a && scheme!=0x080b {
      return {"ok":false,"error":"unsupported TLS signature scheme"}
   }
   if scheme==0x0807 {
      mut seed=_tls_ed25519_seed(private_key_pem)
      if seed.len!=32 { return {"ok":false,"error":"invalid Ed25519 PKCS#8 private key"} }
      def signed=ed25519_sign_ct(seed,message)
      mut i=0
      while i<seed.len { seed[i]=0 i+=1 }
      if !signed.get("ok",false) || signed.get("sig",[]).len!=64 {
         return {"ok":false,"error":"native Ed25519 signing failed"}
      }
      return {"ok":true,"scheme":scheme,"signature":signed.get("sig",[])}
   }
   mut byte_index=0
   while byte_index<message.len {
      def value=message.get(byte_index,nil)
      if !is_int(value) || int(value)<0 || int(value)>255 {
         return {"ok":false,"error":"invalid signing message byte"}
      }
      byte_index+=1
   }
   #linux {
      def pem=malloc(private_key_pem.len)
      if !pem { return {"ok":false,"error":"allocation failed"} }
      mut i=0
      while i<private_key_pem.len { store8(pem,load8(private_key_pem,i)&255,i) i+=1 }
      def bio=_tls_sign_bio_new(pem,private_key_pem.len)
      if !bio { memset(pem,0,private_key_pem.len) free(pem) return {"ok":false,"error":"PEM buffer rejected"} }
      def key=_tls_sign_pem_read(bio,0,0,0)
      _=_tls_sign_bio_free(bio)
      if !key { memset(pem,0,private_key_pem.len) free(pem) return {"ok":false,"error":"private key parse failed"} }
      def key_type=_tls_sign_pkey_type(key)
      def bits=_tls_sign_pkey_bits(key)
      def pss_pss=scheme==0x0809 || scheme==0x080a || scheme==0x080b
      def rsa_pss=scheme==0x0804 || scheme==0x0805 || scheme==0x0806 || pss_pss
      def wanted_type=scheme==0x0807 ? 1087 : (scheme==0x0403 || scheme==0x0503 || scheme==0x0603 ? 408 : (pss_pss?912:6))
      def wanted_bits=scheme==0x0403 ? 256 : (scheme==0x0503 ? 384 : (scheme==0x0603 ? 521 : 0))
      mut group_ok=wanted_bits==0
      if wanted_bits>0 {
         def group_mem=malloc(128)
         def group_len_mem=malloc(8)
         if group_mem && group_len_mem {
            memset(group_mem,0,128)
            memset(group_len_mem,0,8)
            if _tls_sign_group_name(key,group_mem,128,group_len_mem)==1 {
               def group_len=int(load64(group_len_mem,0))
               mut group=""
               mut j=0
               while j<group_len && j<127 { group=group+chr(load8(group_mem,j)&255) j+=1 }
               group_ok=wanted_bits==256 ? (group=="prime256v1"||group=="secp256r1") :
                  (wanted_bits==384 ? (group=="secp384r1"||group=="P-384") :
                     (group=="secp521r1"||group=="P-521"))
            }
         }
         if group_mem { memset(group_mem,0,128) free(group_mem) }
         if group_len_mem { free(group_len_mem) }
      }
      if key_type!=wanted_type || (wanted_bits>0 && bits!=wanted_bits) ||
         !group_ok || (rsa_pss && bits<2048) {
         _tls_sign_pkey_free(key)
         memset(pem,0,private_key_pem.len)
         free(pem)
         return {"ok":false,"error":"private key does not match signature scheme"}
      }
      def ctx=_tls_sign_md_ctx_new()
      if !ctx {
         _tls_sign_pkey_free(key)
         memset(pem,0,private_key_pem.len)
         free(pem)
         return {"ok":false,"error":"signature context allocation failed"}
      }
      def md=scheme==0x0403 || scheme==0x0804 || scheme==0x0809 ? _tls_sign_sha256() :
         (scheme==0x0503 || scheme==0x0805 || scheme==0x080a ? _tls_sign_sha384() :
            (scheme==0x0603 || scheme==0x0806 || scheme==0x080b ? _tls_sign_sha512() : 0))
      def pctx_mem=malloc(8)
      if !pctx_mem { _tls_sign_md_ctx_free(ctx) _tls_sign_pkey_free(key) memset(pem,0,private_key_pem.len) free(pem) return {"ok":false,"error":"allocation failed"} }
      memset(pctx_mem,0,8)
      mut ok=_tls_sign_init(ctx,pctx_mem,md,0,key)==1
      mut stage=ok?"init":"sign init failed"
      def pctx=load64(pctx_mem,0)
      free(pctx_mem)
      if ok && rsa_pss {
         def salt_len=scheme==0x0804 || scheme==0x0809 ? 32 :
            (scheme==0x0805 || scheme==0x080a ? 48 : 64)
         ok=pctx!=0 && _tls_sign_rsa_padding(pctx,6)>0 &&
            _tls_sign_rsa_saltlen(pctx,salt_len)>0 && _tls_sign_rsa_mgf1(pctx,md)>0
         if !ok { stage="RSA-PSS setup failed" }
      }
      def msg=malloc(message.len>0?message.len:1)
      if !msg { ok=false stage="allocation failed" }
      if msg {
         i=0
         while i<message.len { store8(msg,int(message.get(i,0))&255,i) i+=1 }
      }
      def size_mem=malloc(8)
      if !size_mem { ok=false stage="allocation failed" }
      mut sig=[]
      if ok && size_mem {
         ;; EdDSA is one-shot. Allocate the bounded maximum and sign exactly
         ;; once instead of performing the usual output-size query first.
         def sig_cap=scheme==0x0807 ? 64 : (rsa_pss ? ((bits+7)/8) : (2*((bits+7)/8)+16))
         if sig_cap<1 || sig_cap>16384 { ok=false }
         if ok {
            def out=malloc(sig_cap)
            if !out { ok=false }
            else {
               memset(out,0,sig_cap)
               store64(size_mem,sig_cap,0)
               ok=_tls_sign_once(ctx,out,size_mem,msg,message.len)==1
               if !ok { stage="signature generation failed" }
               if ok {
                  def actual=int(load64(size_mem,0))
                  if actual<1 || actual>sig_cap { ok=false }
                  else {
                     mut j=0
                     while j<actual { sig=sig.append(load8(out,j)&255) j+=1 }
                  }
               }
               memset(out,0,sig_cap)
               free(out)
            }
         }
      }
      if size_mem { free(size_mem) }
      if msg { memset(msg,0,message.len>0?message.len:1) free(msg) }
      _tls_sign_md_ctx_free(ctx)
      _tls_sign_pkey_free(key)
      memset(pem,0,private_key_pem.len)
      free(pem)
      if !ok || sig.len==0 { return {"ok":false,"error":stage} }
      return {"ok":true,"scheme":scheme,"signature":sig}
   }
   {"ok":false,"error":"native TLS private-key provider unavailable on this target"}
}
