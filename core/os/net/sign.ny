;; TLS 1.3 CertificateVerify private-key signing. RSA-PSS private exponentiation uses variable-time bigint power_mod.
;; Ed25519 and P-256/P-384/P-521 ECDSA use Ny-native signing paths. RSA-PSS
;; uses the Ny RSA and PSS implementation with fresh OS-CSPRNG salt. Other
;; provider-backed schemes are handled by the platform signing provider.
;; Private key material is supplied as unencrypted PEM.
module core.os.net.sign(tls13_private_key_sign, tls13_signing_available)
use core
use core.math.bin (zero_list)
use core.math.public_key.ecc.edwards (ed25519_sign)
use core.math.public_key.ecc.p256 (p256_sign_rfc6979, p256_public_key_sec1)
use core.math.public_key.ecc.p384 (p384_ecdsa_sign_sha384, p384_public_key_sec1)
use core.math.public_key.ecc.p521 (p521_ecdsa_sign_sha512, p521_public_key_sec1)
use core.math.public_key.rsa.key (rsa_private_pem_values)
use core.math.public_key.rsa.pss (v_rsa_pss_sign, rsa_pss_verify)
use core.math.hash (sha256_bytes)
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
   rt_secure_zero_raw(bytes,bytes.len*8)
   bytes
}

fn _tls_pem_der(str pem, str label) list<int> {
   "Decode one strict PEM block without retaining a second PEM copy."
   if pem.len<64 || pem.len>1048576 { return [] }
   def begin="-----BEGIN "+label+"-----"
   def finish="-----END "+label+"-----"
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
   mut qcount=0
   mut padded=false
   mut i=body_start+1
   while i<end_start {
      def c=load8(pem,i)
      if c==10 || c==13 { i+=1 continue }
      if padded { _=_tls_wipe_bytes(der) return [] }
      def v=_tls_b64_value(c)
      if c==61 { v=-2 }
      if v<0 && v!=-2 { _=_tls_wipe_bytes(der) return [] }
      if qcount==0 { q0=v }
      elif qcount==1 { q1=v }
      elif qcount==2 { q2=v }
      else { q3=v }
      qcount+=1
      if qcount==4 {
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
         qcount=0
      }
      i+=1
   }
   if qcount!=0 || der_len==0 { _=_tls_wipe_bytes(der) return [] }
   mut exact_der=zero_list(der_len)
   i=0
   while i<der_len { exact_der[i]=der[i] i+=1 }
   _=_tls_wipe_bytes(der)
   exact_der
}

fn _tls_rsa_int(list<int> der, int pos, int limit) list<int> {
   def item=_tls_der_tlv(der,pos,limit)
   if !item.get("ok",false) || int(item.get("tag",0))!=2 || int(item.get("len",0))<1 { return [] }
   def start=int(item.get("start",0))
   def end=int(item.get("end",0))
   mut first=start
   if (int(der[first])&128)!=0 { return [] }
   if end-start>1 && der[first]==0 && (int(der[first+1])&128)==0 { return [] }
   if end-start>1 && der[first]==0 { first+=1 }
   mut out=zero_list(end-first)
   mut i=first
   while i<end { out[i-first]=int(der[i])&255 i+=1 }
   out
}

fn _tls_rsa_pss_params_sha256(list<int> der, int start, int end) bool {
   def expected="a00f300d06096086480165030402010500a11c301a06092a864886f70d010108300d06096086480165030402010500a203020120".unhex()
   if end-start!=expected.len { return false }
   mut diff=0
   mut i=0
   while i<expected.len { diff=diff|(int(der[start+i])^int(expected[i])) i+=1 }
   diff==0
}

fn _tls_rsa_private_key(str pem) dict {
   mut der=_tls_pem_der(pem,"PRIVATE KEY")
   mut pss=false
   if der.len>0 {
      def outer=_tls_der_tlv(der,0,der.len)
      if !outer.get("ok",false) || int(outer.get("tag",0))!=48 || int(outer.get("next",-1))!=der.len { _=_tls_wipe_bytes(der) return {"ok":false} }
      mut pos=int(outer.get("start",0))
      def version=_tls_der_tlv(der,pos,int(outer.get("end",0)))
      if !version.get("ok",false) || int(version.get("tag",0))!=2 || int(version.get("len",0))!=1 || int(der[int(version.get("start",0))])!=0 { _=_tls_wipe_bytes(der) return {"ok":false} }
      pos=int(version.get("next",0))
      def algorithm=_tls_der_tlv(der,pos,int(outer.get("end",0)))
      if !algorithm.get("ok",false) || int(algorithm.get("tag",0))!=48 { _=_tls_wipe_bytes(der) return {"ok":false} }
      def apos=int(algorithm.get("start",0))
      def oid=_tls_der_tlv(der,apos,int(algorithm.get("end",0)))
      if !oid.get("ok",false) || int(oid.get("tag",0))!=6 { _=_tls_wipe_bytes(der) return {"ok":false} }
      def oid_start=int(oid.get("start",0))
      def oid_len=int(oid.get("len",0))
      def rsa_oid=[42,134,72,134,247,13,1,1,1]
      def pss_oid=[42,134,72,134,247,13,1,1,10]
      mut oid_diff=0
      if oid_len==rsa_oid.len { mut i=0 while i<oid_len { oid_diff=oid_diff|(int(der[oid_start+i])^rsa_oid[i]) i+=1 } }
      def is_rsa=oid_len==rsa_oid.len && oid_diff==0
      oid_diff=0
      if oid_len==pss_oid.len { mut i=0 while i<oid_len { oid_diff=oid_diff|(int(der[oid_start+i])^pss_oid[i]) i+=1 } }
      def is_pss=oid_len==pss_oid.len && oid_diff==0
      if !is_rsa && !is_pss { _=_tls_wipe_bytes(der) return {"ok":false} }
      if is_pss {
         def param_pos=int(oid.get("next",0))
         if param_pos>=int(algorithm.get("end",0)) { _=_tls_wipe_bytes(der) return {"ok":false} }
         def params=_tls_der_tlv(der,param_pos,int(algorithm.get("end",0)))
         if !params.get("ok",false) || int(params.get("tag",0))!=48 || int(params.get("next",0))!=int(algorithm.get("end",0)) || !_tls_rsa_pss_params_sha256(der,int(params.get("start",0)),int(params.get("end",0))) { _=_tls_wipe_bytes(der) return {"ok":false} }
         pss=true
      } else if int(oid.get("next",0))<int(algorithm.get("end",0)) {
         def null_params=_tls_der_tlv(der,int(oid.get("next",0)),int(algorithm.get("end",0)))
         if !null_params.get("ok",false) || int(null_params.get("tag",0))!=5 || int(null_params.get("len",-1))!=0 || int(null_params.get("next",0))!=int(algorithm.get("end",0)) { _=_tls_wipe_bytes(der) return {"ok":false} }
      }
      pos=int(algorithm.get("next",0))
      def private_octets=_tls_der_tlv(der,pos,int(outer.get("end",0)))
      if !private_octets.get("ok",false) || int(private_octets.get("tag",0))!=4 || int(private_octets.get("next",0))!=int(outer.get("end",0)) { _=_tls_wipe_bytes(der) return {"ok":false} }
      mut inner=zero_list(int(private_octets.get("len",0)))
      mut i=0
      while i<inner.len { inner[i]=int(der[int(private_octets.get("start",0))+i])&255 i+=1 }
      _=_tls_wipe_bytes(der)
      der=inner
   } else {
      der=_tls_pem_der(pem,"RSA PRIVATE KEY")
      if der.len==0 { return {"ok":false} }
   }
   def sequence=_tls_der_tlv(der,0,der.len)
   if !sequence.get("ok",false) || int(sequence.get("tag",0))!=48 || int(sequence.get("next",-1))!=der.len { _=_tls_wipe_bytes(der) return {"ok":false} }
   mut pos=int(sequence.get("start",0))
   mut field=0
   while field<9 {
      def integer=_tls_der_tlv(der,pos,int(sequence.get("end",0)))
      if !integer.get("ok",false) || int(integer.get("tag",0))!=2 || int(integer.get("len",0))<1 || _tls_rsa_int(der,pos,int(sequence.get("end",0))).len==0 {
         _=_tls_wipe_bytes(der)
         return {"ok":false}
      }
      if field==0 && (int(integer.get("len",0))!=1 || int(der[int(integer.get("start",0))])!=0) {
         _=_tls_wipe_bytes(der)
         return {"ok":false}
      }
      pos=int(integer.get("next",0))
      field+=1
   }
   if pos!=int(sequence.get("end",0)) { _=_tls_wipe_bytes(der) return {"ok":false} }
   def values=rsa_private_pem_values(pem)
   _=_tls_wipe_bytes(der)
   if values.len!=8 { return {"ok":false} }
   {"ok":true,"n":Z(values[0]),"e":Z(values[1]),"d":Z(values[2]),"pss":pss}
}

fn _tls_rsa_random(int n) list<int> {
   if n<1 || n>64 { return [] }
   def buf=malloc(n)
   if !buf { return [] }
   mut fd=-1
   mut failed=false
   #linux {
      match sys_open("/dev/urandom",0,0) { err(_) -> { failed=true } ok(v) -> { fd=int(v) } }
      mut off=0
      while !failed && off<n {
         match sys_read(fd,buf+off,n-off) { err(_) -> { failed=true } ok(v) -> { if int(v)<=0 { failed=true } else { off+=int(v) } } }
      }
      if fd>=0 { sys_close_quiet(fd) }
   } #else { failed=true } #endif
   mut out=[]
   if !failed { mut i=0 while i<n { out=out.append(load8(buf,i)&255) i+=1 } }
   rt_secure_zero_raw(buf,n)
   free(buf)
   if failed { return [] }
   out
}

fn _tls_native_rsa_pss_sign(str pem, list message, int scheme) dict {
   def key=_tls_rsa_private_key(pem)
   if !key.get("ok",false) { return {"ok":false,"error":"invalid RSA private key DER"} }
   def alg=scheme==0x0804 || scheme==0x0809 ? "sha256" :
   (scheme==0x0805 || scheme==0x080a ? "sha384" : "sha512")
   def salt_len=alg=="sha256"?32:(alg=="sha384"?48:64)
   if key.get("pss",false) && scheme!=0x0809 { return {"ok":false,"error":"RSA-PSS key parameters reject signature scheme"} }
   if !key.get("pss",false) && (scheme==0x0809 || scheme==0x080a || scheme==0x080b) {
      return {"ok":false,"error":"rsa_pss_pss scheme requires an RSA-PSS key"}
   }
   def bigint n=Z(key.get("n",0))
   def bigint e=Z(key.get("e",0))
   def bigint d=Z(key.get("d",0))
   def bits=bigint_bit_length(n)
   if bits<2048 || bits>8192 || bits%8!=0 || bigint_lt(e,65537) || bigint_gt(e,4294967295) || (e&1)==0 || bigint_le(d,1) || bigint_ge(d,n) {
      return {"ok":false,"error":"RSA key parameters outside supported bounds"}
   }
   mut list<int> salt=_tls_rsa_random(salt_len)
   if salt.len!=salt_len { return {"ok":false,"error":"OS CSPRNG unavailable for RSA-PSS salt"} }
   mut signature=v_rsa_pss_sign(message,d,n,alg,salt)
   _=_tls_wipe_bytes(salt)
   if signature.len!=bits/8 || !rsa_pss_verify(message,signature,e,n,alg,salt_len) {
      _=_tls_wipe_bytes(signature)
      return {"ok":false,"error":"native RSA-PSS signing or self-check failed"}
   }
   {"ok":true,"scheme":scheme,"signature":signature}
}

fn _tls_pkcs8_der(str pem) list<int> {
   _tls_pem_der(pem,"PRIVATE KEY")
}

fn _tls_ed25519_seed(str pem) list<int> {
   mut der=_tls_pkcs8_der(pem)
   if der.len==0 { return [] }
   def seed=_tls_ed25519_seed_der(der)
   _=_tls_wipe_bytes(der)
   seed
}

fn _tls_p256_scalar_der(list<int> der) list<int> {
   "Extract a 32-byte secp256r1 scalar from strict PKCS#8 DER."
   if der.len<80 || der.len>65536 { _=_tls_wipe_bytes(der) return [] }
   def outer=_tls_der_tlv(der,0,der.len)
   if !outer.get("ok",false) || int(outer.get("tag",0))!=0x30 || int(outer.get("next",-1))!=der.len {
      _=_tls_wipe_bytes(der)
      return []
   }
   def seq_end=int(outer.get("end",0))
   def version=_tls_der_tlv(der,int(outer.get("start",0)),seq_end)
   if !version.get("ok",false) || int(version.get("tag",0))!=2 || int(version.get("len",0))!=1 ||
   int(der[int(version.get("start",0))])!=0 {
      _=_tls_wipe_bytes(der)
      return []
   }
   def algorithm=_tls_der_tlv(der,int(version.get("next",0)),seq_end)
   if !algorithm.get("ok",false) || int(algorithm.get("tag",0))!=0x30 {
      _=_tls_wipe_bytes(der)
      return []
   }
   def alg_oid=_tls_der_tlv(der,int(algorithm.get("start",0)),int(algorithm.get("end",0)))
   if !alg_oid.get("ok",false) || int(alg_oid.get("tag",0))!=6 || int(alg_oid.get("len",0))!=7 ||
   int(der[int(alg_oid.get("start",0))])!=0x2a || int(der[int(alg_oid.get("start",0))+1])!=0x86 ||
   int(der[int(alg_oid.get("start",0))+2])!=0x48 || int(der[int(alg_oid.get("start",0))+3])!=0xce ||
   int(der[int(alg_oid.get("start",0))+4])!=0x3d || int(der[int(alg_oid.get("start",0))+5])!=0x02 ||
   int(der[int(alg_oid.get("start",0))+6])!=0x01 {
      _=_tls_wipe_bytes(der)
      return []
   }
   def curve_oid=_tls_der_tlv(der,int(alg_oid.get("next",0)),int(algorithm.get("end",0)))
   if !curve_oid.get("ok",false) || int(curve_oid.get("tag",0))!=6 || int(curve_oid.get("len",0))!=8 ||
   int(der[int(curve_oid.get("start",0))])!=0x2a || int(der[int(curve_oid.get("start",0))+1])!=0x86 ||
   int(der[int(curve_oid.get("start",0))+2])!=0x48 || int(der[int(curve_oid.get("start",0))+3])!=0xce ||
   int(der[int(curve_oid.get("start",0))+4])!=0x3d || int(der[int(curve_oid.get("start",0))+5])!=0x03 ||
   int(der[int(curve_oid.get("start",0))+6])!=0x01 || int(der[int(curve_oid.get("start",0))+7])!=0x07 ||
   int(curve_oid.get("next",-1))!=int(algorithm.get("end",-2)) {
      _=_tls_wipe_bytes(der)
      return []
   }
   def private_octets=_tls_der_tlv(der,int(algorithm.get("next",0)),seq_end)
   if !private_octets.get("ok",false) || int(private_octets.get("tag",0))!=4 || int(private_octets.get("next",-1))!=seq_end {
      _=_tls_wipe_bytes(der)
      return []
   }
   def ec_private=_tls_der_tlv(der,int(private_octets.get("start",0)),int(private_octets.get("end",0)))
   if !ec_private.get("ok",false) || int(ec_private.get("tag",0))!=0x30 ||
   int(ec_private.get("next",-1))!=int(private_octets.get("end",-2)) {
      _=_tls_wipe_bytes(der)
      return []
   }
   def ec_version=_tls_der_tlv(der,int(ec_private.get("start",0)),int(ec_private.get("end",0)))
   def scalar_octets=_tls_der_tlv(der,int(ec_version.get("next",0)),int(ec_private.get("end",0)))
   if !ec_version.get("ok",false) || int(ec_version.get("tag",0))!=2 || int(ec_version.get("len",0))!=1 ||
   int(der[int(ec_version.get("start",0))])!=1 || !scalar_octets.get("ok",false) ||
   int(scalar_octets.get("tag",0))!=4 || int(scalar_octets.get("len",0))!=32 {
      _=_tls_wipe_bytes(der)
      return []
   }
   mut scalar=zero_list(32)
   mut i=0
   while i<32 {
      scalar[i]=int(der[int(scalar_octets.get("start",0))+i])&255
      i+=1
   }
   mut q=int(scalar_octets.get("next",0))
   mut seen_params=false
   mut seen_public=false
   mut embedded_public=[]
   mut optional_ok=true
   while q<int(ec_private.get("end",0)) && optional_ok {
      def optional=_tls_der_tlv(der,q,int(ec_private.get("end",0)))
      if !optional.get("ok",false) { optional_ok=false }
      elif int(optional.get("tag",0))==0xa0 && !seen_params && !seen_public {
         def params=_tls_der_tlv(der,int(optional.get("start",0)),int(optional.get("end",0)))
         optional_ok=params.get("ok",false) && int(params.get("tag",0))==6 && int(params.get("len",0))==8 &&
         int(params.get("next",-1))==int(optional.get("end",-2)) &&
         int(der[int(params.get("start",0))])==0x2a && int(der[int(params.get("start",0))+1])==0x86 &&
         int(der[int(params.get("start",0))+2])==0x48 && int(der[int(params.get("start",0))+3])==0xce &&
         int(der[int(params.get("start",0))+4])==0x3d && int(der[int(params.get("start",0))+5])==0x03 &&
         int(der[int(params.get("start",0))+6])==0x01 && int(der[int(params.get("start",0))+7])==0x07
         seen_params=true
      } elif int(optional.get("tag",0))==0xa1 && !seen_public {
         def bits=_tls_der_tlv(der,int(optional.get("start",0)),int(optional.get("end",0)))
         optional_ok=bits.get("ok",false) && int(bits.get("tag",0))==3 && int(bits.get("len",0))==66 &&
         int(bits.get("next",-1))==int(optional.get("end",-2)) && int(der[int(bits.get("start",0))])==0 &&
         int(der[int(bits.get("start",0))+1])==4
         if optional_ok {
            embedded_public=zero_list(65)
            i=0
            while i<65 { embedded_public[i]=int(der[int(bits.get("start",0))+1+i])&255 i+=1 }
         }
         seen_public=true
      } else { optional_ok=false }
      q=int(optional.get("next",q))
   }
   if optional_ok && seen_public {
      def derived_public=p256_public_key_sec1(scalar)
      optional_ok=derived_public.len==65
      i=0
      while optional_ok && i<65 { optional_ok=int(derived_public[i])==int(embedded_public[i]) i+=1 }
   }
   if !optional_ok {
      i=0
      while i<scalar.len { scalar[i]=0 i+=1 }
      i=0
      while i<embedded_public.len { embedded_public[i]=0 i+=1 }
      _=_tls_wipe_bytes(der)
      return []
   }
   i=0
   while i<embedded_public.len { embedded_public[i]=0 i+=1 }
   _=_tls_wipe_bytes(der)
   scalar
}

fn _tls_p384_scalar_der(list<int> der) list<int> {
   "Extract and validate a secp384r1 scalar from strict PKCS#8 DER."
   if der.len<96 || der.len>65536 { _=_tls_wipe_bytes(der) return [] }
   def outer=_tls_der_tlv(der,0,der.len)
   if !outer.get("ok",false) || int(outer.get("tag",0))!=0x30 || int(outer.get("next",-1))!=der.len { _=_tls_wipe_bytes(der) return [] }
   def seq_end=int(outer.get("end",0))
   def version=_tls_der_tlv(der,int(outer.get("start",0)),seq_end)
   if !version.get("ok",false) || int(version.get("tag",0))!=2 || int(version.get("len",0))!=1 || int(der[int(version.get("start",0))])!=0 { _=_tls_wipe_bytes(der) return [] }
   def algorithm=_tls_der_tlv(der,int(version.get("next",0)),seq_end)
   if !algorithm.get("ok",false) || int(algorithm.get("tag",0))!=0x30 { _=_tls_wipe_bytes(der) return [] }
   def alg_oid=_tls_der_tlv(der,int(algorithm.get("start",0)),int(algorithm.get("end",0)))
   if !alg_oid.get("ok",false) || int(alg_oid.get("tag",0))!=6 || int(alg_oid.get("len",0))!=7 ||
   int(der[int(alg_oid.get("start",0))])!=0x2a || int(der[int(alg_oid.get("start",0))+1])!=0x86 ||
   int(der[int(alg_oid.get("start",0))+2])!=0x48 || int(der[int(alg_oid.get("start",0))+3])!=0xce ||
   int(der[int(alg_oid.get("start",0))+4])!=0x3d || int(der[int(alg_oid.get("start",0))+5])!=0x02 ||
   int(der[int(alg_oid.get("start",0))+6])!=0x01 { _=_tls_wipe_bytes(der) return [] }
   def curve_oid=_tls_der_tlv(der,int(alg_oid.get("next",0)),int(algorithm.get("end",0)))
   if !curve_oid.get("ok",false) || int(curve_oid.get("tag",0))!=6 || int(curve_oid.get("len",0))!=5 ||
   int(der[int(curve_oid.get("start",0))])!=0x2b || int(der[int(curve_oid.get("start",0))+1])!=0x81 ||
   int(der[int(curve_oid.get("start",0))+2])!=0x04 || int(der[int(curve_oid.get("start",0))+3])!=0x00 ||
   int(der[int(curve_oid.get("start",0))+4])!=0x22 || int(curve_oid.get("next",-1))!=int(algorithm.get("end",-2)) {
      _=_tls_wipe_bytes(der) return []
   }
   def private_octets=_tls_der_tlv(der,int(algorithm.get("next",0)),seq_end)
   if !private_octets.get("ok",false) || int(private_octets.get("tag",0))!=4 || int(private_octets.get("next",-1))!=seq_end { _=_tls_wipe_bytes(der) return [] }
   def ec_private=_tls_der_tlv(der,int(private_octets.get("start",0)),int(private_octets.get("end",0)))
   if !ec_private.get("ok",false) || int(ec_private.get("tag",0))!=0x30 || int(ec_private.get("next",-1))!=int(private_octets.get("end",-2)) { _=_tls_wipe_bytes(der) return [] }
   def ec_version=_tls_der_tlv(der,int(ec_private.get("start",0)),int(ec_private.get("end",0)))
   def scalar_octets=_tls_der_tlv(der,int(ec_version.get("next",0)),int(ec_private.get("end",0)))
   if !ec_version.get("ok",false) || int(ec_version.get("tag",0))!=2 || int(ec_version.get("len",0))!=1 ||
   int(der[int(ec_version.get("start",0))])!=1 || !scalar_octets.get("ok",false) ||
   int(scalar_octets.get("tag",0))!=4 || int(scalar_octets.get("len",0))!=48 { _=_tls_wipe_bytes(der) return [] }
   mut scalar=zero_list(48)
   mut i=0
   while i<48 { scalar[i]=int(der[int(scalar_octets.get("start",0))+i])&255 i+=1 }
   mut q=int(scalar_octets.get("next",0))
   mut seen_params=false
   mut seen_public=false
   mut embedded_public=[]
   mut optional_ok=true
   while q<int(ec_private.get("end",0)) && optional_ok {
      def optional=_tls_der_tlv(der,q,int(ec_private.get("end",0)))
      if !optional.get("ok",false) { optional_ok=false }
      elif int(optional.get("tag",0))==0xa0 && !seen_params && !seen_public {
         def params=_tls_der_tlv(der,int(optional.get("start",0)),int(optional.get("end",0)))
         optional_ok=params.get("ok",false) && int(params.get("tag",0))==6 && int(params.get("len",0))==5 &&
         int(params.get("next",-1))==int(optional.get("end",-2)) && int(der[int(params.get("start",0))])==0x2b &&
         int(der[int(params.get("start",0))+1])==0x81 && int(der[int(params.get("start",0))+2])==0x04 &&
         int(der[int(params.get("start",0))+3])==0x00 && int(der[int(params.get("start",0))+4])==0x22
         seen_params=true
      } elif int(optional.get("tag",0))==0xa1 && !seen_public {
         def bits=_tls_der_tlv(der,int(optional.get("start",0)),int(optional.get("end",0)))
         optional_ok=bits.get("ok",false) && int(bits.get("tag",0))==3 && int(bits.get("len",0))==98 &&
         int(bits.get("next",-1))==int(optional.get("end",-2)) && int(der[int(bits.get("start",0))])==0 &&
         int(der[int(bits.get("start",0))+1])==4
         if optional_ok {
            embedded_public=zero_list(97)
            i=0
            while i<97 { embedded_public[i]=int(der[int(bits.get("start",0))+1+i])&255 i+=1 }
         }
         seen_public=true
      } else { optional_ok=false }
      q=int(optional.get("next",q))
   }
   if optional_ok && seen_public {
      def derived_public=p384_public_key_sec1(scalar)
      optional_ok=derived_public.len==97
      i=0
      while optional_ok && i<97 { optional_ok=int(derived_public[i])==int(embedded_public[i]) i+=1 }
   }
   if !optional_ok {
      i=0
      while i<scalar.len { scalar[i]=0 i+=1 }
      i=0
      while i<embedded_public.len { embedded_public[i]=0 i+=1 }
      _=_tls_wipe_bytes(der)
      return []
   }
   i=0
   while i<embedded_public.len { embedded_public[i]=0 i+=1 }
   _=_tls_wipe_bytes(der)
   scalar
}

fn _tls_p521_scalar_der(list<int> der) list<int> {
   "Extract and validate a secp521r1 scalar from strict PKCS#8 DER."
   if der.len<100 || der.len>65536 { _=_tls_wipe_bytes(der) return [] }
   def outer=_tls_der_tlv(der,0,der.len)
   if !outer.get("ok",false) || int(outer.get("tag",0))!=0x30 || int(outer.get("next",-1))!=der.len { _=_tls_wipe_bytes(der) return [] }
   def seq_end=int(outer.get("end",0))
   def version=_tls_der_tlv(der,int(outer.get("start",0)),seq_end)
   if !version.get("ok",false) || int(version.get("tag",0))!=2 || int(version.get("len",0))!=1 || int(der[int(version.get("start",0))])!=0 { _=_tls_wipe_bytes(der) return [] }
   def algorithm=_tls_der_tlv(der,int(version.get("next",0)),seq_end)
   if !algorithm.get("ok",false) || int(algorithm.get("tag",0))!=0x30 { _=_tls_wipe_bytes(der) return [] }
   def alg_oid=_tls_der_tlv(der,int(algorithm.get("start",0)),int(algorithm.get("end",0)))
   if !alg_oid.get("ok",false) || int(alg_oid.get("tag",0))!=6 || int(alg_oid.get("len",0))!=7 ||
   int(der[int(alg_oid.get("start",0))])!=0x2a || int(der[int(alg_oid.get("start",0))+1])!=0x86 ||
   int(der[int(alg_oid.get("start",0))+2])!=0x48 || int(der[int(alg_oid.get("start",0))+3])!=0xce ||
   int(der[int(alg_oid.get("start",0))+4])!=0x3d || int(der[int(alg_oid.get("start",0))+5])!=0x02 ||
   int(der[int(alg_oid.get("start",0))+6])!=0x01 { _=_tls_wipe_bytes(der) return [] }
   def curve_oid=_tls_der_tlv(der,int(alg_oid.get("next",0)),int(algorithm.get("end",0)))
   if !curve_oid.get("ok",false) || int(curve_oid.get("tag",0))!=6 || int(curve_oid.get("len",0))!=5 ||
   int(der[int(curve_oid.get("start",0))])!=0x2b || int(der[int(curve_oid.get("start",0))+1])!=0x81 ||
   int(der[int(curve_oid.get("start",0))+2])!=0x04 || int(der[int(curve_oid.get("start",0))+3])!=0x00 ||
   int(der[int(curve_oid.get("start",0))+4])!=0x23 || int(curve_oid.get("next",-1))!=int(algorithm.get("end",-2)) {
      _=_tls_wipe_bytes(der) return []
   }
   def private_octets=_tls_der_tlv(der,int(algorithm.get("next",0)),seq_end)
   if !private_octets.get("ok",false) || int(private_octets.get("tag",0))!=4 || int(private_octets.get("next",-1))!=seq_end { _=_tls_wipe_bytes(der) return [] }
   def ec_private=_tls_der_tlv(der,int(private_octets.get("start",0)),int(private_octets.get("end",0)))
   if !ec_private.get("ok",false) || int(ec_private.get("tag",0))!=0x30 || int(ec_private.get("next",-1))!=int(private_octets.get("end",-2)) { _=_tls_wipe_bytes(der) return [] }
   def ec_version=_tls_der_tlv(der,int(ec_private.get("start",0)),int(ec_private.get("end",0)))
   def scalar_octets=_tls_der_tlv(der,int(ec_version.get("next",0)),int(ec_private.get("end",0)))
   if !ec_version.get("ok",false) || int(ec_version.get("tag",0))!=2 || int(ec_version.get("len",0))!=1 ||
   int(der[int(ec_version.get("start",0))])!=1 || !scalar_octets.get("ok",false) ||
   int(scalar_octets.get("tag",0))!=4 || int(scalar_octets.get("len",0))!=66 { _=_tls_wipe_bytes(der) return [] }
   mut scalar=zero_list(66)
   mut i=0
   while i<66 { scalar[i]=int(der[int(scalar_octets.get("start",0))+i])&255 i+=1 }
   mut q=int(scalar_octets.get("next",0))
   mut seen_params=false
   mut seen_public=false
   mut embedded_public=[]
   mut optional_ok=true
   while q<int(ec_private.get("end",0)) && optional_ok {
      def optional=_tls_der_tlv(der,q,int(ec_private.get("end",0)))
      if !optional.get("ok",false) { optional_ok=false }
      elif int(optional.get("tag",0))==0xa0 && !seen_params && !seen_public {
         def params=_tls_der_tlv(der,int(optional.get("start",0)),int(optional.get("end",0)))
         optional_ok=params.get("ok",false) && int(params.get("tag",0))==6 && int(params.get("len",0))==5 &&
         int(params.get("next",-1))==int(optional.get("end",-2)) && int(der[int(params.get("start",0))])==0x2b &&
         int(der[int(params.get("start",0))+1])==0x81 && int(der[int(params.get("start",0))+2])==0x04 &&
         int(der[int(params.get("start",0))+3])==0x00 && int(der[int(params.get("start",0))+4])==0x22
         seen_params=true
      } elif int(optional.get("tag",0))==0xa1 && !seen_public {
         def bits=_tls_der_tlv(der,int(optional.get("start",0)),int(optional.get("end",0)))
         optional_ok=bits.get("ok",false) && int(bits.get("tag",0))==3 && int(bits.get("len",0))==134 &&
         int(bits.get("next",-1))==int(optional.get("end",-2)) && int(der[int(bits.get("start",0))])==0 &&
         int(der[int(bits.get("start",0))+1])==4
         if optional_ok {
            embedded_public=zero_list(133)
            i=0
            while i<133 { embedded_public[i]=int(der[int(bits.get("start",0))+1+i])&255 i+=1 }
         }
         seen_public=true
      } else { optional_ok=false }
      q=int(optional.get("next",q))
   }
   if optional_ok && seen_public {
      def derived_public=p521_public_key_sec1(scalar)
      optional_ok=derived_public.len==133
      i=0
      while optional_ok && i<133 { optional_ok=int(derived_public[i])==int(embedded_public[i]) i+=1 }
   }
   if !optional_ok {
      i=0
      while i<scalar.len { scalar[i]=0 i+=1 }
      i=0
      while i<embedded_public.len { embedded_public[i]=0 i+=1 }
      _=_tls_wipe_bytes(der)
      return []
   }
   i=0
   while i<embedded_public.len { embedded_public[i]=0 i+=1 }
   _=_tls_wipe_bytes(der)
   scalar
}

fn _tls_der_wrap(int tag, list<int> payload) list<int> {
   mut header=[tag]
   if payload.len<128 { header=header.append(payload.len) }
   else {
      mut encoded=[]
      mut n=payload.len
      while n>0 { encoded=encoded.append(n&255) n=n>>8 }
      header=header.append(128+encoded.len)
      mut i=encoded.len-1
      while i>=0 { header=header.append(encoded[i]) i-=1 }
   }
   mut out=header
   mut i=0
   while i<payload.len { out=out.append(int(payload[i])&255) i+=1 }
   out
}

fn _tls_p256_pkcs8_from_sec1(list<int> ec_der) list<int> {
   mut alg=[6,7,0x2a,0x86,0x48,0xce,0x3d,0x02,0x01,
      6,8,0x2a,0x86,0x48,0xce,0x3d,0x03,0x01,0x07]
   def algorithm=_tls_der_wrap(0x30,alg)
   def private_octets=_tls_der_wrap(4,ec_der)
   mut body=[2,1,0]
   mut i=0
   while i<algorithm.len { body=body.append(algorithm[i]) i+=1 }
   i=0
   while i<private_octets.len { body=body.append(private_octets[i]) i+=1 }
   _tls_der_wrap(0x30,body)
}

fn _tls_p256_scalar(str pem) list<int> {
   mut der=_tls_pkcs8_der(pem)
   if der.len>0 { return _tls_p256_scalar_der(der) }
   mut ec_der=_tls_pem_der(pem,"EC PRIVATE KEY")
   if ec_der.len==0 { return [] }
   mut wrapped=_tls_p256_pkcs8_from_sec1(ec_der)
   _=_tls_wipe_bytes(ec_der)
   _tls_p256_scalar_der(wrapped)
}

fn _tls_p384_pkcs8_from_sec1(list<int> ec_der) list<int> {
   mut alg=[6,7,0x2a,0x86,0x48,0xce,0x3d,0x02,0x01,6,5,0x2b,0x81,0x04,0x00,0x22]
   def algorithm=_tls_der_wrap(0x30,alg)
   def private_octets=_tls_der_wrap(4,ec_der)
   mut body=[2,1,0]
   mut i=0
   while i<algorithm.len { body=body.append(algorithm[i]) i+=1 }
   i=0
   while i<private_octets.len { body=body.append(private_octets[i]) i+=1 }
   _tls_der_wrap(0x30,body)
}

fn _tls_p384_scalar(str pem) list<int> {
   mut der=_tls_pkcs8_der(pem)
   if der.len>0 { return _tls_p384_scalar_der(der) }
   mut ec_der=_tls_pem_der(pem,"EC PRIVATE KEY")
   if ec_der.len==0 { return [] }
   mut wrapped=_tls_p384_pkcs8_from_sec1(ec_der)
   _=_tls_wipe_bytes(ec_der)
   _tls_p384_scalar_der(wrapped)
}

fn _tls_p521_pkcs8_from_sec1(list<int> ec_der) list<int> {
   mut alg=[6,7,0x2a,0x86,0x48,0xce,0x3d,0x02,0x01,6,5,0x2b,0x81,0x04,0x00,0x23]
   def algorithm=_tls_der_wrap(0x30,alg)
   def private_octets=_tls_der_wrap(4,ec_der)
   mut body=[2,1,0]
   mut i=0
   while i<algorithm.len { body=body.append(algorithm[i]) i+=1 }
   i=0
   while i<private_octets.len { body=body.append(private_octets[i]) i+=1 }
   _tls_der_wrap(0x30,body)
}

fn _tls_p521_scalar(str pem) list<int> {
   mut der=_tls_pkcs8_der(pem)
   if der.len>0 { return _tls_p521_scalar_der(der) }
   mut ec_der=_tls_pem_der(pem,"EC PRIVATE KEY")
   if ec_der.len==0 { return [] }
   mut wrapped=_tls_p521_pkcs8_from_sec1(ec_der)
   _=_tls_wipe_bytes(ec_der)
   _tls_p521_scalar_der(wrapped)
}

fn _tls_ecdsa_raw_der(list<int> raw,int scalar_bytes) list<int> {
   if scalar_bytes<1 || raw.len!=scalar_bytes*2 { return [] }
   mut body=[]
   mut part=0
   while part<2 {
      def start=part*scalar_bytes
      mut first=start
      while first<start+scalar_bytes-1 && int(raw[first])==0 { first+=1 }
      def needs_zero=(int(raw[first])&128)!=0
      def length=start+scalar_bytes-first+(needs_zero?1:0)
      body=body.append(2).append(length)
      if needs_zero { body=body.append(0) }
      mut i=first
      while i<start+scalar_bytes { body=body.append(int(raw[i])&255) i+=1 }
      part+=1
   }
   _tls_der_wrap(0x30,body)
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
      def signed=ed25519_sign(seed,message)
      _=_tls_wipe_bytes(seed)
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
   if scheme==0x0403 {
      mut scalar=_tls_p256_scalar(private_key_pem)
      if scalar.len!=32 { return {"ok":false,"error":"invalid P-256 PKCS#8 private key"} }
      def signed=p256_sign_rfc6979(scalar,sha256_bytes(message))
      _=_tls_wipe_bytes(scalar)
      if !signed.get("ok",false) || signed.get("der",[]).len<8 {
         return {"ok":false,"error":"native P-256 signing failed"}
      }
      return {"ok":true,"scheme":scheme,"signature":signed.get("der",[])}
   }
   if scheme==0x0503 {
      mut scalar=_tls_p384_scalar(private_key_pem)
      if scalar.len!=48 { return {"ok":false,"error":"invalid P-384 PKCS#8 or SEC1 private key"} }
      def signed=p384_ecdsa_sign_sha384(scalar,message)
      _=_tls_wipe_bytes(scalar)
      if !signed.get("ok",false) || signed.get("signature",[]).len!=96 {
         return {"ok":false,"error":"native P-384 signing failed"}
      }
      def der_signature=_tls_ecdsa_raw_der(signed.get("signature",[]),48)
      if der_signature.len==0 { return {"ok":false,"error":"native P-384 signature encoding failed"} }
      return {"ok":true,"scheme":scheme,"signature":der_signature}
   }
   if scheme==0x0603 {
      mut scalar=_tls_p521_scalar(private_key_pem)
      if scalar.len!=66 { return {"ok":false,"error":"invalid P-521 PKCS#8 or SEC1 private key"} }
      def signed=p521_ecdsa_sign_sha512(scalar,message)
      _=_tls_wipe_bytes(scalar)
      if !signed.get("ok",false) || signed.get("signature",[]).len!=132 {
         return {"ok":false,"error":"native P-521 signing failed"}
      }
      def der_signature=_tls_ecdsa_raw_der(signed.get("signature",[]),66)
      if der_signature.len==0 { return {"ok":false,"error":"native P-521 signature encoding failed"} }
      return {"ok":true,"scheme":scheme,"signature":der_signature}
   }
   if scheme==0x0804 || scheme==0x0805 || scheme==0x0806 ||
   scheme==0x0809 || scheme==0x080a || scheme==0x080b {
      return _tls_native_rsa_pss_sign(private_key_pem,message,scheme)
   }
   #linux {
      def pem=malloc(private_key_pem.len)
      if !pem { return {"ok":false,"error":"allocation failed"} }
      mut i=0
      while i<private_key_pem.len { store8(pem,load8(private_key_pem,i)&255,i) i+=1 }
      def bio=_tls_sign_bio_new(pem,private_key_pem.len)
      if !bio { rt_secure_zero_raw(pem,private_key_pem.len) free(pem) return {"ok":false,"error":"PEM buffer rejected"} }
      def key=_tls_sign_pem_read(bio,0,0,0)
      _=_tls_sign_bio_free(bio)
      if !key { rt_secure_zero_raw(pem,private_key_pem.len) free(pem) return {"ok":false,"error":"private key parse failed"} }
      def key_type=_tls_sign_pkey_type(key)
      def bits=_tls_sign_pkey_bits(key)
      def pss_pss=scheme==0x0809 || scheme==0x080a || scheme==0x080b
      def wanted_type=scheme==0x0503 || scheme==0x0603 ? 408 : (pss_pss?912:6)
      def wanted_bits=scheme==0x0503 ? 384 : (scheme==0x0603 ? 521 : 0)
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
               group_ok=wanted_bits==384 ? (group=="secp384r1"||group=="P-384") :
               (group=="secp521r1"||group=="P-521")
            }
         }
         if group_mem { memset(group_mem,0,128) free(group_mem) }
         if group_len_mem { free(group_len_mem) }
      }
      if key_type!=wanted_type || (wanted_bits>0 && bits!=wanted_bits) ||
      !group_ok {
         _tls_sign_pkey_free(key)
         rt_secure_zero_raw(pem,private_key_pem.len)
         free(pem)
         return {"ok":false,"error":"private key does not match signature scheme"}
      }
      def ctx=_tls_sign_md_ctx_new()
      if !ctx {
         _tls_sign_pkey_free(key)
         rt_secure_zero_raw(pem,private_key_pem.len)
         free(pem)
         return {"ok":false,"error":"signature context allocation failed"}
      }
      def md=scheme==0x0804 || scheme==0x0809 ? _tls_sign_sha256() :
      (scheme==0x0503 || scheme==0x0805 || scheme==0x080a ? _tls_sign_sha384() :
         (scheme==0x0603 || scheme==0x0806 || scheme==0x080b ? _tls_sign_sha512() : 0))
      def pctx_mem=malloc(8)
      if !pctx_mem { _tls_sign_md_ctx_free(ctx) _tls_sign_pkey_free(key) rt_secure_zero_raw(pem,private_key_pem.len) free(pem) return {"ok":false,"error":"allocation failed"} }
      memset(pctx_mem,0,8)
      mut ok=_tls_sign_init(ctx,pctx_mem,md,0,key)==1
      mut stage=ok?"init":"sign init failed"
      def pctx=load64(pctx_mem,0)
      free(pctx_mem)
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
         def sig_cap=2*((bits+7)/8)+16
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
      rt_secure_zero_raw(pem,private_key_pem.len)
      free(pem)
      if !ok || sig.len==0 { return {"ok":false,"error":stage} }
      return {"ok":true,"scheme":scheme,"signature":sig}
   }
   {"ok":false,"error":"native TLS private-key provider unavailable on this target"}
}
