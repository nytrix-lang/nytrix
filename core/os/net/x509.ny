;; Keywords: net x509 rfc5280 der certificate pem
;; Strict DER reader and bounded X.509 v3 certificate decoder.
;; This module deliberately stores exact DER slices for names and TBS bytes.
;; Chain checks compare issuer/subject DER exactly, enforce CA/key-usage and time
;; constraints, then verify signatures; peer identity comes from SAN only.
;; References:
;; - core.os.net
;; - RFC 5280
module core.os.net.x509(x509_der_tlv, x509_parse_der, x509_match_host,
   x509_verify_chain, x509_verify_chain_with_roots, x509_crl_signature_valid, x509_pem_certificates, x509_load_system_roots,
   x509_root_index, x509_reset_system_roots, x509_load_roots, x509_parse_time)
use core
use core.str (_substr)
use core.os.net.bytes (net_bytes_eq)
use core.str (split, strip, startswith)
use core.os
use core.os.time as wallclock
use core.os.net.err (NET_OK, NET_EINVAL, NET_EBADRESP, NET_EPROTO, NET_ENOTFOUND)
use core.os.net.socket (ipv6_parse)
use core.math.hash (sha256_bytes, sha384_bytes, sha512_bytes)
use core.math.bin (bytes_to_hex, bytes_to_long)
use core.math.big (bigint_bit_length)
use core.math.public_key.ecc.ecdsa (ecdsa_verify_der, ecdsa_verify_sec1)
use core.math.public_key.ecc.edwards (ed25519_verify)
use core.math.public_key.rsa.pkcs1_v15 (rsa_pkcs1_v15_verify)
use core.math.public_key.rsa.pss (rsa_pss_verify)

def X509_MAX_DER = 1048576
def X509_MAX_CHAIN = 8
def X509_MAX_SAN = 32

fn _xbyte(any b, int i) int {
   if i < 0 || i >= b.len { return -1 }
   if is_bytes(b) { return load8(b,i) & 255 }
   int(b[i]) & 255
}

fn _x_eq(any a, int ao, int an, any b, int bo, int bn) bool {
   if an != bn { return false }
   mut i = 0
   while i < an {
      if _xbyte(a, ao + i) != _xbyte(b, bo + i) { return false }
      i += 1
   }
   true
}

fn _x_copy(any b, int off, int len) list<int> {
   if off<0||len<0||off+len>b.len { return [] }
   mut out = list(len)
   mut i = 0
   while i < len {
      out[i] = _xbyte(b, off + i)
      i += 1
   }
   out
}

;; Returns tag/value offset/value length/next offset. end is exclusive.
fn x509_der_tlv(any b, int pos, int end) dict {
   if pos < 0 || end < pos || end > b.len || pos + 2 > end { return {"ok":false} }
   def tag = _xbyte(b, pos)
   if (tag & 31) == 31 { return {"ok":false} }
   def first = _xbyte(b, pos + 1)
   mut p = pos + 2
   mut n = 0
   if first < 128 {
      n = first
   } else {
      def count = first & 127
      if count == 0 || count > 4 || p + count > end || _xbyte(b, p) == 0 { return {"ok":false} }
      mut i = 0
      while i < count {
         n = (n << 8) | _xbyte(b, p + i)
         i += 1
      }
      if n < 128 { return {"ok":false} }
      p += count
   }
   if n > end - p { return {"ok":false} }
   {"ok":true, "tag":tag, "start":pos, "off":p, "len":n, "next":p+n}
}

fn _x_tlv(any b, int p, int end, int tag) dict {
   def t = x509_der_tlv(b, p, end)
   if !t["ok"] || t["tag"] != tag { return {"ok":false} }
   t
}

fn _x_oid_canonical(any b, dict t) bool {
   if !t["ok"] || t["tag"]!=6 || t["len"]==0 { return false }
   mut at_start=true
   mut i=0
   while i<t["len"] {
      def c=_xbyte(b,t["off"]+i)
      if at_start && c==128 { return false }
      at_start=(c & 128)==0
      i+=1
   }
   at_start
}

fn _x_der_valid(any b, int pos, int end, int depth) bool {
   if depth>16 { return false }
   def t=x509_der_tlv(b,pos,end)
   if !t["ok"] { return false }
   def constructed=(t["tag"] & 32)!=0
   def cls=(t["tag"] >> 6) & 3
   def num=t["tag"] & 31
   if cls==0 {
      if (num==16 || num==17) && !constructed { return false }
      if constructed && num!=16 && num!=17 { return false }
      if num==1 && (t["len"]!=1 || (_xbyte(b,t["off"])!=0 && _xbyte(b,t["off"])!=255)) { return false }
      if num==2 || num==10 {
         if t["len"]==0 { return false }
         if t["len"]>1 {
            def a=_xbyte(b,t["off"])
            def z=_xbyte(b,t["off"]+1)
            if a==0 && (z & 128)==0 { return false }
            if a==255 && (z & 128)!=0 { return false }
         }
      }
      if num==3 {
         if t["len"]==0 { return false }
         def unused=_xbyte(b,t["off"])
         if unused>7 || (t["len"]==1 && unused!=0) { return false }
         if unused>0 && (_xbyte(b,t["next"]-1) & ((1<<unused)-1))!=0 { return false }
      }
      if num==5 && t["len"]!=0 { return false }
      if num==6 && !_x_oid_canonical(b,t) { return false }
   }
   if constructed {
      mut p=t["off"]
      while p<t["next"] {
         def child=x509_der_tlv(b,p,t["next"])
         if !child["ok"] || !_x_der_valid(b,p,t["next"],depth+1) { return false }
         p=child["next"]
      }
      if p!=t["next"] { return false }
   }
   true
}

fn _x_oid(any b, dict t, str hex) bool {
   if !t["ok"] || t["tag"] != 6 || t["len"] * 2 != hex.len { return false }
   def digits = "0123456789abcdef"
   mut i = 0
   while i < t["len"] {
      def v = _xbyte(b, t["off"] + i)
      def a = _substr(digits, v >> 4, (v >> 4) + 1)
      def c = _substr(digits, v & 15, (v & 15) + 1)
      if _substr(hex, i * 2, i * 2 + 2) != a + c { return false }
      i += 1
   }
   true
}

fn _x_aia_valid(any b, dict octets) bool {
   "Validate the DER structure and GeneralName choices in AuthorityInfoAccess."
   def seq=_x_tlv(b,octets["off"],octets["next"],48)
   if !seq["ok"] || seq["next"]!=octets["next"] || seq["len"]==0 ||
   !_x_der_valid(b,seq["start"],seq["next"],0) { return false }
   mut p=seq["off"]
   mut count=0
   while p<seq["next"] {
      def desc=_x_tlv(b,p,seq["next"],48)
      if !desc["ok"] { return false }
      def method=_x_tlv(b,desc["off"],desc["next"],6)
      if !method["ok"] || !_x_oid_canonical(b,method) { return false }
      def location=x509_der_tlv(b,method["next"],desc["next"])
      if !location["ok"] || location["next"]!=desc["next"] { return false }
      def tag=int(location["tag"])
      if tag!=160 && tag!=129 && tag!=130 && tag!=163 && tag!=164 && tag!=165 && tag!=134 && tag!=135 && tag!=136 {
         return false
      }
      if tag==129 || tag==130 || tag==134 {
         if int(location["len"])==0 { return false }
         mut i=0
         while i<int(location["len"]) {
            def c=_xbyte(b,int(location["off"])+i)
            if c<1 || c>127 { return false }
            i+=1
         }
      }
      if tag==135 && int(location["len"])!=4 && int(location["len"])!=16 { return false }
      if tag==136 {
         if int(location["len"])==0 { return false }
         mut at_start=true
         mut i=0
         while i<int(location["len"]) {
            def c=_xbyte(b,int(location["off"])+i)
            if at_start && c==128 { return false }
            at_start=(c&128)==0
            i+=1
         }
         if !at_start { return false }
      }
      p=desc["next"]
      count+=1
   }
   p==seq["next"] && count>0
}

fn _x_dn_caseignore_oid(any b,dict oid) bool {
   _x_oid(b,oid,"550403") || _x_oid(b,oid,"550406") || _x_oid(b,oid,"550407") ||
   _x_oid(b,oid,"550408") || _x_oid(b,oid,"550409") || _x_oid(b,oid,"55040a") ||
   _x_oid(b,oid,"55040b") || _x_oid(b,oid,"55040c") || _x_oid(b,oid,"2a864886f70d010901")
}

fn _x_dn_string_value(any b,dict value) dict {
   "Normalize supported ASCII DirectoryString values for X.500 case-ignore matching."
   def tag=int(value.get("tag",0))
   def off=int(value.get("off",0))
   def len=int(value.get("len",0))
   mut raw=[]
   mut i=0
   if tag==30 {
      if (len&1)!=0 { return {"ok":false} }
      while i<len {
         def cp=(_xbyte(b,off+i)<<8)|_xbyte(b,off+i+1)
         if cp<32 || cp>126 { return {"ok":false} }
         raw=raw.append(cp)
         i+=2
      }
   } elif tag==28 {
      if len%4!=0 { return {"ok":false} }
      while i<len {
         def cp=(_xbyte(b,off+i)<<24)|(_xbyte(b,off+i+1)<<16)|(_xbyte(b,off+i+2)<<8)|_xbyte(b,off+i+3)
         if cp<32 || cp>126 { return {"ok":false} }
         raw=raw.append(cp)
         i+=4
      }
   } elif tag==12 || tag==19 || tag==20 || tag==22 || tag==18 {
      while i<len {
         def c=_xbyte(b,off+i)
         if c<32 || c>126 { return {"ok":false} }
         raw=raw.append(c)
         i+=1
      }
   } else { return {"ok":false} }
   mut normalized=[]
   mut pending_space=false
   i=0
   while i<raw.len {
      def c=int(raw[i])
      if c==32 { if normalized.len>0 { pending_space=true } }
      else {
         if pending_space { normalized=normalized.append(32) pending_space=false }
         normalized=normalized.append(c>=65&&c<=90?c+32:c)
      }
      i+=1
   }
   {"ok":true,"value":normalized}
}

fn _x_dn_atv_equal(any left,dict left_atv,any right,dict right_atv) bool {
   def loid=_x_tlv(left,int(left_atv.get("off",0)),int(left_atv.get("next",0)),6)
   def roid=_x_tlv(right,int(right_atv.get("off",0)),int(right_atv.get("next",0)),6)
   if !loid.get("ok",false)||!roid.get("ok",false)||
   !_x_eq(left,int(loid.get("off",0)),int(loid.get("len",0)),right,int(roid.get("off",0)),int(roid.get("len",0))) { return false }
   def lv=x509_der_tlv(left,int(loid.get("next",0)),int(left_atv.get("next",0)))
   def rv=x509_der_tlv(right,int(roid.get("next",0)),int(right_atv.get("next",0)))
   if !lv.get("ok",false)||!rv.get("ok",false)||lv.get("next",-1)!=left_atv.get("next",-2)||rv.get("next",-1)!=right_atv.get("next",-2) { return false }
   if lv.get("tag",0)==rv.get("tag",1)&&lv.get("len",0)==rv.get("len",-1)&&
   _x_eq(left,int(lv.get("off",0)),int(lv.get("len",0)),right,int(rv.get("off",0)),int(rv.get("len",0))) { return true }
   if !_x_dn_caseignore_oid(left,loid) { return false }
   def lnorm=_x_dn_string_value(left,lv)
   def rnorm=_x_dn_string_value(right,rv)
   lnorm.get("ok",false)&&rnorm.get("ok",false)&&
   net_bytes_eq(lnorm.get("value",[]),rnorm.get("value",[]))
}

fn _x_dn_rdn_equal(any left,dict lrdn,any right,dict rrdn) bool {
   if lrdn.get("tag",0)!=49||rrdn.get("tag",0)!=49 { return false }
   mut litems=[]
   mut p=int(lrdn.get("off",0))
   while p<int(lrdn.get("next",0)) {
      def atv=_x_tlv(left,p,int(lrdn.get("next",0)),48)
      if !atv.get("ok",false) { return false }
      litems=litems.append(atv)
      p=int(atv.get("next",p))
   }
   mut ritems=[]
   p=int(rrdn.get("off",0))
   while p<int(rrdn.get("next",0)) {
      def atv=_x_tlv(right,p,int(rrdn.get("next",0)),48)
      if !atv.get("ok",false) { return false }
      ritems=ritems.append(atv)
      p=int(atv.get("next",p))
   }
   if litems.len==0||litems.len!=ritems.len { return false }
   mut used=[]
   mut i=0
   while i<ritems.len { used=used.append(false) i+=1 }
   i=0
   while i<litems.len {
      mut found=false
      mut j=0
      while j<ritems.len {
         if !used[j] && _x_dn_atv_equal(left,litems[i],right,ritems[j]) {
            used[j]=true
            found=true
            j=ritems.len
         } else { j+=1 }
      }
      if !found { return false }
      i+=1
   }
   true
}

fn _x_dn_name_valid(any b,int start,int end) bool {
   def name=_x_tlv(b,start,end,48)
   if !name.get("ok",false)||name.get("next",-1)!=end { return false }
   mut p=int(name.get("off",0))
   mut rdn_count=0
   while p<int(name.get("next",0)) {
      def rdn=_x_tlv(b,p,int(name.get("next",0)),49)
      if !rdn.get("ok",false)||rdn.get("len",0)==0 { return false }
      mut q=int(rdn.get("off",0))
      mut count=0
      while q<int(rdn.get("next",0)) {
         def atv=_x_tlv(b,q,int(rdn.get("next",0)),48)
         if !atv.get("ok",false) { return false }
         def oid=_x_tlv(b,int(atv.get("off",0)),int(atv.get("next",0)),6)
         def value=x509_der_tlv(b,int(oid.get("next",0)),int(atv.get("next",0)))
         if !oid.get("ok",false)||!_x_oid_canonical(b,oid)||!value.get("ok",false)||
         value.get("next",-1)!=atv.get("next",-2)||!_x_der_valid(b,int(value.get("start",0)),int(value.get("next",0)),0) { return false }
         count+=1
         if count>X509_MAX_SAN { return false }
         q=int(atv.get("next",q))
      }
      if count==0 { return false }
      p=int(rdn.get("next",p))
      rdn_count+=1
      if rdn_count>X509_MAX_SAN { return false }
   }
   true
}

fn _x_dn_prefix_match(any child,any base) bool {
   if !_x_dn_name_valid(child,0,child.len)||!_x_dn_name_valid(base,0,base.len) { return false }
   def cn=_x_tlv(child,0,child.len,48)
   def bn=_x_tlv(base,0,base.len,48)
   mut cp=int(cn.get("off",0))
   mut bp=int(bn.get("off",0))
   while bp<int(bn.get("next",0)) {
      if cp>=int(cn.get("next",0)) { return false }
      def crdn=_x_tlv(child,cp,int(cn.get("next",0)),49)
      def brdn=_x_tlv(base,bp,int(bn.get("next",0)),49)
      if !crdn.get("ok",false)||!brdn.get("ok",false)||!_x_dn_rdn_equal(child,crdn,base,brdn) { return false }
      cp=int(crdn.get("next",cp))
      bp=int(brdn.get("next",bp))
   }
   true
}

fn _x_dn_constraints_allow(list permitted,list excluded,any subject,list san_names) bool {
   mut names=[]
   if is_list(subject)&&subject.len>0 { names=names.append(subject) }
   mut i=0
   while i<san_names.len { names=names.append(san_names.get(i,[])) i+=1 }
   i=0
   while i<names.len {
      def name=names.get(i,[])
      if !is_list(name)||!_x_dn_name_valid(name,0,name.len) { return false }
      mut matched=permitted.len==0
      mut j=0
      while j<permitted.len {
         if _x_dn_prefix_match(name,permitted.get(j,[])) { matched=true }
         j+=1
      }
      if !matched { return false }
      j=0
      while j<excluded.len {
         if _x_dn_prefix_match(name,excluded.get(j,[])) { return false }
         j+=1
      }
      i+=1
   }
   true
}

fn _x_days(int y, int m, int d) int {
   ;; Proleptic Gregorian days from 1970-01-01.
   mut yy = y
   if m <= 2 { yy -= 1 }
   def era = yy / 400
   def yoe = yy - era * 400
   mut mp = m
   if m > 2 { mp -= 3 } else { mp += 9 }
   def doy = (153 * mp + 2) / 5 + d - 1
   def doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
   era * 146097 + doe - 719468
}

fn _x_digits(any b, int off, int count) int {
   mut v = 0
   mut i = 0
   while i < count {
      def c = _xbyte(b, off + i)
      if c < 48 || c > 57 { return -1 }
      v = v * 10 + c - 48
      i += 1
   }
   v
}

fn _x_leap_year(int y) bool {
   (y % 4 == 0 && y % 100 != 0) || y % 400 == 0
}

;; Calendar length of month `mo` (1..12) in year `y`: rejects Feb 30/31,
;; Apr 31 and Feb 29 outside leap years.
fn _x_days_in_month(int y, int mo) int {
   if mo == 2 { return _x_leap_year(y) ? 29 : 28 }
   if mo == 4 || mo == 6 || mo == 9 || mo == 11 { return 30 }
   31
}

fn _x_time(any b, dict t) int {
   if !t["ok"] { return -1 }
   def utc = t["tag"] == 23
   if !utc && t["tag"] != 24 { return -1 }
   def need = utc ? 13 : 15
   if t["len"] != need || _xbyte(b, t["off"] + need - 1) != 90 { return -1 }
   def yy0 = _x_digits(b, t["off"], utc ? 2 : 4)
   if yy0 < 0 { return -1 }
   mut y = yy0
   mut p = t["off"] + (utc ? 2 : 4)
   if utc { y = yy0 < 50 ? yy0 + 2000 : yy0 + 1900 }
   def mo = _x_digits(b, p, 2)
   def da = _x_digits(b, p + 2, 2)
   def hh = _x_digits(b, p + 4, 2)
   def mm = _x_digits(b, p + 6, 2)
   def ss = _x_digits(b, p + 8, 2)
   ;; _x_digits returns -1 for a non-digit, so the lower bounds matter too.
   if mo < 1 || mo > 12 || da < 1 || da > _x_days_in_month(y, mo) { return -1 }
   if hh < 0 || hh > 23 || mm < 0 || mm > 59 || ss < 0 || ss > 59 { return -1 }
   _x_days(y, mo, da) * 86400 + hh * 3600 + mm * 60 + ss
}

;; Unix seconds of an encoded UTCTime / GeneralizedTime TLV, or -1 when it
;; is malformed or names an impossible calendar date.
fn x509_parse_time(list<int> der) int {
   def t = x509_der_tlv(der, 0, der.len)
   if !t["ok"] || t["next"] != der.len { return -1 }
   _x_time(der, t)
}

fn _x_parse_validity(any b, dict v) dict {
   if !v["ok"] { return {"ok":false} }
   def a = x509_der_tlv(b, v["off"], v["next"])
   if !a["ok"] { return {"ok":false} }
   def z = x509_der_tlv(b, a["next"], v["next"])
   if !z["ok"] || z["next"] != v["next"] { return {"ok":false} }
   def nb = _x_time(b, a)
   def na = _x_time(b, z)
   if nb < 0 || na < nb { return {"ok":false} }
   {"ok":true, "not_before":nb, "not_after":na}
}

fn _x_hash_algorithm(any b, dict alg) str {
   if !alg.get("ok",false) || int(alg.get("tag",0))!=48 { return "" }
   def oid=_x_tlv(b,int(alg["off"]),int(alg["next"]),6)
   if !oid.get("ok",false) { return "" }
   mut valid=int(oid["next"])==int(alg["next"])
   if !valid {
      def nullp=_x_tlv(b,int(oid["next"]),int(alg["next"]),5)
      valid=nullp.get("ok",false) && int(nullp.get("len",-1))==0 && int(nullp.get("next",-1))==int(alg["next"])
   }
   if !valid { return "" }
   if _x_oid(b,oid,"2b0e03021a") { return "sha1" }
   if _x_oid(b,oid,"608648016503040204") { return "sha224" }
   if _x_oid(b,oid,"608648016503040201") { return "sha256" }
   if _x_oid(b,oid,"608648016503040202") { return "sha384" }
   if _x_oid(b,oid,"608648016503040203") { return "sha512" }
   ""
}

fn _x_pss_key_params(any b, dict alg) dict {
   def oid=_x_tlv(b,int(alg["off"]),int(alg["next"]),6)
   if !oid.get("ok",false) || !_x_oid(b,oid,"2a864886f70d01010a") { return {"ok":false} }
   if int(oid["next"])==int(alg["next"]) { return {"ok":true,"restricted":false} }
   def params=_x_tlv(b,int(oid["next"]),int(alg["next"]),48)
   if !params.get("ok",false) || int(params["next"])!=int(alg["next"]) { return {"ok":false} }
   mut hash_name="sha1"
   mut mgf_hash="sha1"
   mut salt_min=20
   mut trailer=1
   mut p=int(params["off"])
   mut prev_tag=159
   while p<int(params["next"]) {
      def field=x509_der_tlv(b,p,int(params["next"]))
      if !field.get("ok",false) || int(field["tag"])<160 || int(field["tag"])>163 || int(field["tag"])<=prev_tag { return {"ok":false} }
      prev_tag=int(field["tag"])
      if int(field["tag"])==160 {
         def hseq=_x_tlv(b,int(field["off"]),int(field["next"]),48)
         if !hseq.get("ok",false) || int(hseq["next"])!=int(field["next"]) { return {"ok":false} }
         hash_name=_x_hash_algorithm(b,hseq)
         if hash_name=="" { return {"ok":false} }
      } elif int(field["tag"])==161 {
         def mgf=_x_tlv(b,int(field["off"]),int(field["next"]),48)
         if !mgf.get("ok",false) { return {"ok":false} }
         def moid=_x_tlv(b,int(mgf["off"]),int(mgf["next"]),6)
         if !moid.get("ok",false) || !_x_oid(b,moid,"2a864886f70d010108") { return {"ok":false} }
         def mh=x509_der_tlv(b,int(moid["next"]),int(mgf["next"]))
         if !mh.get("ok",false) || int(mh["next"])!=int(mgf["next"]) { return {"ok":false} }
         mgf_hash=_x_hash_algorithm(b,mh)
         if mgf_hash=="" { return {"ok":false} }
      } elif int(field["tag"])==162 || int(field["tag"])==163 {
         def value=_x_tlv(b,int(field["off"]),int(field["next"]),2)
         if !value.get("ok",false) || int(value["next"])!=int(field["next"]) || int(value["len"])==0 || int(value["len"])>3 || (_xbyte(b,int(value["off"]))&128)!=0 { return {"ok":false} }
         if int(value["len"])>1 && _xbyte(b,int(value["off"]))==0 && (_xbyte(b,int(value["off"])+1)&128)==0 { return {"ok":false} }
         mut n=0
         mut i=0
         while i<int(value["len"]) { n=n*256+_xbyte(b,int(value["off"])+i) i+=1 }
         if int(field["tag"])==162 { salt_min=n }
         else {
            if n!=1 { return {"ok":false} }
            trailer=n
         }
      }
      p=int(field["next"])
   }
   {"ok":true,"restricted":true,"hash":hash_name,"mgf_hash":mgf_hash,"salt_min":salt_min,"trailer":trailer}
}

fn _x_pss_key_allows(dict pk, str hash_name, int salt_len) bool {
   if pk.get("alg","")=="rsa" { return true }
   if pk.get("alg","")!="rsa-pss" { return false }
   if !pk.get("pss_restricted",false) { return true }
   pk.get("pss_hash","")==hash_name && pk.get("pss_mgf_hash","")==hash_name &&
   int(pk.get("pss_trailer",0))==1 && salt_len>=int(pk.get("pss_salt_min",65536))
}

;; TLS certificate RSA keys follow the deployed WebPKI bounds: at least
;; 2048 modulus bits, a whole-byte modulus size, and a small odd public
;; exponent. This also rejects malformed oversized exponents before any
;; signature verification is attempted.
fn _x_rsa_public_key_allowed(any n_bytes, any e_bytes) bool {
   if n_bytes.len<1 || e_bytes.len<1 || e_bytes.len>5 { return false }
   def bits=bigint_bit_length(bytes_to_long(n_bytes))
   if bits<2048 || bits%8!=0 || (int(n_bytes.get(n_bytes.len-1,0))&1)==0 { return false }
   mut exponent=0
   mut i=0
   while i<e_bytes.len {
      exponent=exponent*256+int(e_bytes.get(i,0))
      i+=1
   }
   exponent>=3 && exponent<=4294967295 && (exponent&1)==1
}

;; Validate an IA5 dNSName as a DNS name before using it as certificate
;; identity material. A wildcard is allowed only as the complete leftmost
;; label; underscores, empty labels, and oversized labels are rejected.
fn _x_dns_name_valid(any name) bool {
   if name.len==0 || name.len>254 { return false }
   mut end=name.len
   if int(name.get(end-1,0))==46 { end-=1 }
   if end==0 || end>253 { return false }
   mut start=0
   mut labels=0
   while start<end {
      mut stop=start
      while stop<end && int(name.get(stop,0))!=46 { stop+=1 }
      def len=stop-start
      if len==0 || len>63 { return false }
      def wildcard=start==0 && len==1 && int(name.get(start,0))==42 && stop<end
      if !wildcard {
         if int(name.get(start,0))==45 || int(name.get(stop-1,0))==45 { return false }
         mut i=start
         while i<stop {
            def c=int(name.get(i,0))&255
            if !((c>=65&&c<=90)||(c>=97&&c<=122)||(c>=48&&c<=57)||c==45) { return false }
            i+=1
         }
      }
      labels+=1
      start=stop+1
   }
   labels>=1
}

fn _x_ia5_text_valid(any value) bool {
   if value.len==0 { return false }
   mut i=0
   while i<value.len {
      def c=int(value.get(i,0))&255
      if c<1 || c>127 { return false }
      i+=1
   }
   true
}

fn _x_spki(any b, dict spki) dict {
   if !spki["ok"] { return {"ok":false} }
   def alg = _x_tlv(b, spki["off"], spki["next"], 48)
   if !alg["ok"] { return {"ok":false} }
   def oid = _x_tlv(b, alg["off"], alg["next"], 6)
   if !oid["ok"] { return {"ok":false} }
   def bits = _x_tlv(b, alg["next"], spki["next"], 3)
   if !bits["ok"] || bits["next"] != spki["next"] || bits["len"] < 1 || _xbyte(b,bits["off"]) != 0 { return {"ok":false} }
   def key_off = bits["off"] + 1
   def key_len = bits["len"] - 1
   if _x_oid(b, oid, "2a864886f70d010101") {
      ;; rsaEncryption accepts absent parameters for compatibility with
      ;; deployed certificates, or one canonical NULL. Other parameters
      ;; change the key algorithm's meaning and must not be ignored.
      mut params_ok=oid["next"]==alg["next"]
      if !params_ok {
         def nullp=_x_tlv(b,oid["next"],alg["next"],5)
         params_ok=nullp["ok"] && nullp["len"]==0 && nullp["next"]==alg["next"]
      }
      if !params_ok { return {"ok":false} }
      def rs = x509_der_tlv(b,key_off,key_off+key_len)
      if !rs["ok"] || rs["tag"] != 48 || rs["next"] != key_off + key_len { return {"ok":false} }
      def n = _x_tlv(b, rs["off"], rs["next"], 2)
      if !n["ok"] { return {"ok":false} }
      def e = _x_tlv(b, n["next"], rs["next"], 2)
      if !e["ok"] || e["next"] != rs["next"] || n["len"] == 0 || e["len"] == 0 { return {"ok":false} }
      def n_bytes=_x_copy(b,n["off"],n["len"])
      def e_bytes=_x_copy(b,e["off"],e["len"])
      return {"ok":true,"alg":"rsa","n":n_bytes,"e":e_bytes}
   }
   if _x_oid(b,oid,"2a864886f70d01010a") {
      def params=_x_pss_key_params(b,alg)
      if !params.get("ok",false) { return {"ok":false} }
      def rs=x509_der_tlv(b,key_off,key_off+key_len)
      if !rs.get("ok",false) || int(rs["tag"])!=48 || int(rs["next"])!=key_off+key_len { return {"ok":false} }
      def n=_x_tlv(b,int(rs["off"]),int(rs["next"]),2)
      if !n.get("ok",false) { return {"ok":false} }
      def e=_x_tlv(b,int(n["next"]),int(rs["next"]),2)
      if !e.get("ok",false) || int(e["next"])!=int(rs["next"]) || int(n["len"])==0 || int(e["len"])==0 { return {"ok":false} }
      def n_bytes=_x_copy(b,int(n["off"]),int(n["len"]))
      def e_bytes=_x_copy(b,int(e["off"]),int(e["len"]))
      mut out={"ok":true,"alg":"rsa-pss","n":n_bytes,"e":e_bytes,"pss_restricted":params.get("restricted",false)}
      if params.get("restricted",false) {
         out["pss_hash"]=params.get("hash","")
         out["pss_mgf_hash"]=params.get("mgf_hash","")
         out["pss_salt_min"]=params.get("salt_min",0)
         out["pss_trailer"]=params.get("trailer",1)
      }
      return out
   }
   if _x_oid(b, oid, "2a8648ce3d0201") {
      def curve = x509_der_tlv(b, oid["next"], alg["next"])
      if !curve["ok"] || curve["next"]!=alg["next"] { return {"ok":false} }
      if _x_oid(b, curve, "2a8648ce3d030107") { return {"ok":true,"alg":"p256","point":_x_copy(b,key_off,key_len)} }
      if _x_oid(b, curve, "2b81040022") { return {"ok":true,"alg":"p384","point":_x_copy(b,key_off,key_len)} }
      if _x_oid(b, curve, "2b81040023") { return {"ok":true,"alg":"p521","point":_x_copy(b,key_off,key_len)} }
      return {"ok":false}
   }
   if _x_oid(b, oid, "2b6570") && alg["next"] == oid["next"] && key_len == 32 {
      return {"ok":true,"alg":"ed25519","point":_x_copy(b,key_off,key_len)}
   }
   {"ok":false}
}

;; Extract legacy emailAddress attributes so RFC 5280 rfc822Name constraints
;; also cover subject DNs on certificates that do not carry subjectAltName.
fn _x_subject_emails(any b, dict subject) dict {
   if !subject.get("ok",false) || subject.get("tag",0)!=48 { return {"ok":false} }
   mut emails=[]
   mut rdn_pos=int(subject.get("off",0))
   def subject_end=int(subject.get("next",0))
   while rdn_pos<subject_end {
      def rdn=_x_tlv(b,rdn_pos,subject_end,49)
      if !rdn.get("ok",false) || int(rdn.get("len",0))==0 { return {"ok":false} }
      mut attr_pos=int(rdn["off"])
      while attr_pos<int(rdn["next"]) {
         def attr=_x_tlv(b,attr_pos,int(rdn["next"]),48)
         if !attr.get("ok",false) { return {"ok":false} }
         def oid=_x_tlv(b,int(attr["off"]),int(attr["next"]),6)
         if !oid.get("ok",false) { return {"ok":false} }
         def value=x509_der_tlv(b,int(oid["next"]),int(attr["next"]))
         if !value.get("ok",false) || int(value["next"])!=int(attr["next"]) { return {"ok":false} }
         if _x_oid(b,oid,"2a864886f70d010901") {
            if int(value["tag"])!=22 || int(value["len"])==0 { return {"ok":false} }
            mut i=0
            while i<int(value["len"]) {
               def c=_xbyte(b,int(value["off"])+i)
               if c<1 || c>127 { return {"ok":false} }
               i+=1
            }
            emails=emails.append(_x_copy(b,int(value["off"]),int(value["len"])))
         }
         attr_pos=int(attr["next"])
      }
      rdn_pos=int(rdn["next"])
   }
   {"ok":rdn_pos==subject_end,"emails":emails}
}

fn _x_pss_hash(any b, dict alg) str {
   def oid=_x_tlv(b,alg["off"],alg["next"],6)
   if !oid["ok"] || !_x_oid(b,oid,"2a864886f70d01010a") { return "" }
   def params=_x_tlv(b,oid["next"],alg["next"],48)
   if !params["ok"] || params["next"] != alg["next"] { return "" }
   mut p=params["off"]
   mut hash_name=""
   mut mgf_hash=""
   mut salt_len=-1
   mut prev_tag=159
   while p<params["next"] {
      def field=x509_der_tlv(b,p,params["next"])
      if !field["ok"] { return "" }
      if field["tag"]<160 || field["tag"]>163 || field["tag"]<=prev_tag { return "" }
      prev_tag=field["tag"]
      if field["tag"]==160 {
         def hseq=_x_tlv(b,field["off"],field["next"],48)
         if !hseq["ok"] { return "" }
         def hoid=_x_tlv(b,hseq["off"],hseq["next"],6)
         if !hoid["ok"] { return "" }
         mut hend=hoid["next"]
         if hend<hseq["next"] {
            def nullp=_x_tlv(b,hend,hseq["next"],5)
            if !nullp["ok"] || nullp["next"]!=hseq["next"] || nullp["len"]!=0 { return "" }
         }
         if _x_oid(b,hoid,"608648016503040201") { hash_name="sha256" }
         if _x_oid(b,hoid,"608648016503040202") { hash_name="sha384" }
         if _x_oid(b,hoid,"608648016503040203") { hash_name="sha512" }
      }
      if field["tag"]==161 {
         def mgf=_x_tlv(b,field["off"],field["next"],48)
         if !mgf["ok"] { return "" }
         def moid=_x_tlv(b,mgf["off"],mgf["next"],6)
         if !moid["ok"] { return "" }
         if !_x_oid(b,moid,"2a864886f70d010108") { return "" }
         def mhseq=_x_tlv(b,moid["next"],mgf["next"],48)
         if !mhseq["ok"] || mhseq["next"]!=mgf["next"] { return "" }
         def mhoid=_x_tlv(b,mhseq["off"],mhseq["next"],6)
         if !mhoid["ok"] { return "" }
         mut mhend=mhoid["next"]
         if mhend<mhseq["next"] {
            def nullp=_x_tlv(b,mhend,mhseq["next"],5)
            if !nullp["ok"] || nullp["next"]!=mhseq["next"] || nullp["len"]!=0 { return "" }
         }
         if _x_oid(b,mhoid,"608648016503040201") { mgf_hash="sha256" }
         if _x_oid(b,mhoid,"608648016503040202") { mgf_hash="sha384" }
         if _x_oid(b,mhoid,"608648016503040203") { mgf_hash="sha512" }
      }
      if field["tag"]==162 {
         def sl=_x_tlv(b,field["off"],field["next"],2)
         if !sl["ok"] || sl["len"]==0 || sl["len"]>2 { return "" }
         salt_len=0
         mut i=0
         while i<sl["len"] {
            salt_len=salt_len*256+_xbyte(b,sl["off"]+i)
            i+=1
         }
      }
      if field["tag"]==163 {
         def tr=_x_tlv(b,field["off"],field["next"],2)
         if !tr["ok"] || tr["len"]!=1 || _xbyte(b,tr["off"])!=1 { return "" }
      }
      p=field["next"]
   }
   if hash_name=="" || hash_name!=mgf_hash { return "" }
   if (hash_name=="sha256" && salt_len!=32) || (hash_name=="sha384" && salt_len!=48) ||
   (hash_name=="sha512" && salt_len!=64) { return "" }
   hash_name
}

fn _x_signature_algorithm(any b, dict alg) str {
   if !alg["ok"] { return "" }
   def oid=_x_tlv(b,alg["off"],alg["next"],6)
   if !oid["ok"] { return "" }
   def param_off=oid["next"]
   if _x_oid(b,oid,"2a864886f70d01010b") || _x_oid(b,oid,"2a864886f70d01010c") {
      mut sig_alg=_x_oid(b,oid,"2a864886f70d01010b")?"rsa-sha256":"rsa-sha384"
      if param_off==alg["next"] { return sig_alg }
      def nullp=_x_tlv(b,param_off,alg["next"],5)
      if !nullp["ok"] || nullp["len"]!=0 || nullp["next"]!=alg["next"] { return "" }
      return sig_alg
   }
   if _x_oid(b,oid,"2a8648ce3d040302") || _x_oid(b,oid,"2a8648ce3d040303") || _x_oid(b,oid,"2a8648ce3d040304") {
      if param_off!=alg["next"] { return "" }
      return _x_oid(b,oid,"2a8648ce3d040302")?"ecdsa-sha256":(_x_oid(b,oid,"2a8648ce3d040303")?"ecdsa-sha384":"ecdsa-sha512")
   }
   if _x_oid(b,oid,"2b6570") {
      if param_off!=alg["next"] { return "" }
      return "ed25519"
   }
   if _x_oid(b,oid,"2a864886f70d01010a") {
      def pss_hash=_x_pss_hash(b,alg)
      if pss_hash=="sha256" { return "rsa-pss-sha256" }
      if pss_hash=="sha384" { return "rsa-pss-sha384" }
      if pss_hash=="sha512" { return "rsa-pss-sha512" }
      return ""
   }
   ;; Reject MD5 and SHA-1 signature OIDs at certificate parse time, including
   ;; self-signed roots. Trust anchors are configured out of band and do not
   ;; need their certificate signature treated as a supported algorithm.
   if _x_oid(b,oid,"2a864886f70d010104") || _x_oid(b,oid,"2a864886f70d010105") ||
   _x_oid(b,oid,"2a8648ce3d0401") { return "" }
   "unknown"
}

fn _x_general_names_scope(any b,int start,int end) dict {
   mut names=[]
   mut p=start
   while p<end {
      def gn=x509_der_tlv(b,p,end)
      if !gn.get("ok",false) { return {"ok":false} }
      def tag=int(gn["tag"])
      if tag!=160&&tag!=129&&tag!=130&&tag!=163&&tag!=164&&tag!=165&&tag!=134&&tag!=135&&tag!=136 {
         return {"ok":false}
      }
      if (tag==129||tag==130||tag==134)&&!_x_ia5_text_valid(_x_copy(b,int(gn["off"]),int(gn["len"]))) { return {"ok":false} }
      if tag==135&&int(gn["len"])!=4&&int(gn["len"])!=16 { return {"ok":false} }
      if tag==164&&!_x_dn_name_valid(b,int(gn["off"]),int(gn["next"])) { return {"ok":false} }
      if tag==136 {
         def oid={"ok":true,"tag":6,"off":int(gn["off"]),"len":int(gn["len"])}
         if !_x_oid_canonical(b,oid) { return {"ok":false} }
      }
      names=names.append({"tag":tag,"value":_x_copy(b,int(gn["off"]),int(gn["len"])),
            "der":_x_copy(b,int(gn["start"]),int(gn["next"])-int(gn["start"]))})
      if names.len>X509_MAX_SAN { return {"ok":false} }
      p=int(gn["next"])
   }
   if names.len==0 { return {"ok":false} }
   {"ok":true,"names":names}
}

fn _x_relative_name_scope_valid(any b,dict rdn) bool {
   if !rdn.get("ok",false)||int(rdn.get("len",0))==0 { return false }
   mut p=int(rdn["off"])
   mut count=0
   while p<int(rdn["next"]) {
      def atv=_x_tlv(b,p,int(rdn["next"]),48)
      if !atv.get("ok",false) { return false }
      def oid=_x_tlv(b,int(atv["off"]),int(atv["next"]),6)
      if !oid.get("ok",false)||!_x_oid_canonical(b,oid) { return false }
      def value=x509_der_tlv(b,int(oid["next"]),int(atv["next"]))
      if !value.get("ok",false)||int(value["next"])!=int(atv["next"])||
      !_x_der_valid(b,int(value["start"]),int(value["next"]),0) { return false }
      count+=1
      if count>X509_MAX_SAN { return false }
      p=int(atv["next"])
   }
   count>0
}

fn _x_distribution_points(any b,dict value) dict {
   def seq=_x_tlv(b,int(value["off"]),int(value["next"]),48)
   if !seq.get("ok",false)||int(seq["next"])!=int(value["next"])||int(seq["len"])==0 { return {"ok":false} }
   mut points=[]
   mut p=int(seq["off"])
   while p<int(seq["next"]) {
      def dp=_x_tlv(b,p,int(seq["next"]),48)
      if !dp.get("ok",false) { return {"ok":false} }
      mut q=int(dp["off"])
      mut previous=-1
      mut distribution_point={}
      mut reasons=[]
      mut crl_issuer=[]
      mut seen=false
      while q<int(dp["next"]) {
         def field=x509_der_tlv(b,q,int(dp["next"]))
         if !field.get("ok",false) { return {"ok":false} }
         def tag=int(field["tag"])
         def rank=tag==160?0:(tag==129?1:(tag==162?2:-1))
         if rank<0||rank<=previous { return {"ok":false} }
         previous=rank
         if tag==160 {
            def choice=x509_der_tlv(b,int(field["off"]),int(field["next"]))
            if !choice.get("ok",false)||int(choice["next"])!=int(field["next"])||
            (int(choice["tag"])!=160&&int(choice["tag"])!=161) { return {"ok":false} }
            if int(choice["tag"])==160 {
               def names=_x_general_names_scope(b,int(choice["off"]),int(choice["next"]))
               if !names.get("ok",false) { return {"ok":false} }
               distribution_point={"kind":"full_name","names":names["names"],
                  "der":_x_copy(b,int(field["start"]),int(field["next"])-int(field["start"]))}
            } else {
               if !_x_relative_name_scope_valid(b,choice) { return {"ok":false} }
               distribution_point={"kind":"relative_name",
                  "der":_x_copy(b,int(field["start"]),int(field["next"])-int(field["start"]))}
            }
            seen=true
         } elif tag==129 {
            if int(field["len"])<2||int(field["len"])>3 { return {"ok":false} }
            def unused=_xbyte(b,int(field["off"]))
            if unused<0||unused>7 { return {"ok":false} }
            def last=_xbyte(b,int(field["next"])-1)
            if unused>0&&(last&((1<<unused)-1))!=0 { return {"ok":false} }
            reasons=_x_copy(b,int(field["off"]),int(field["len"]))
            seen=true
         } else {
            def names=_x_general_names_scope(b,int(field["off"]),int(field["next"]))
            if !names.get("ok",false) { return {"ok":false} }
            crl_issuer=names["names"]
            seen=true
         }
         q=int(field["next"])
      }
      if !seen { return {"ok":false} }
      points=points.append({"distribution_point":distribution_point,"reasons":reasons,
            "crl_issuer":crl_issuer})
      if points.len>X509_MAX_SAN { return {"ok":false} }
      p=int(dp["next"])
   }
   if points.len==0 { return {"ok":false} }
   {"ok":true,"points":points}
}

fn _x_extensions(any b, dict wrapper, dict cert) dict {
   if !wrapper["ok"] { return cert }
   def seq = _x_tlv(b,wrapper["off"],wrapper["next"],48)
   if !seq["ok"] || seq["next"] != wrapper["next"] { return {"ok":false} }
   mut p = seq["off"]
   mut seen=[]
   while p < seq["next"] {
      def ext = _x_tlv(b,p,seq["next"],48)
      if !ext["ok"] { return {"ok":false} }
      def oid = _x_tlv(b,ext["off"],ext["next"],6)
      if !oid["ok"] { return {"ok":false} }
      def raw_oid=_x_copy(b,oid["start"],oid["next"]-oid["start"])
      mut si=0
      while si<seen.len {
         if net_bytes_eq(seen.get(si),raw_oid) { return {"ok":false} }
         si+=1
      }
      seen=seen.append(raw_oid)
      mut q = oid["next"]
      def opt = x509_der_tlv(b,q,ext["next"])
      mut critical=false
      if opt["ok"] && opt["tag"] == 1 {
         if opt["len"]!=1 || _xbyte(b,opt["off"])!=255 { return {"ok":false} }
         critical=true
         q=opt["next"]
      }
      def value = _x_tlv(b,q,ext["next"],4)
      if !value["ok"] || value["next"] != ext["next"] { return {"ok":false} }
      if _x_oid(b,oid,"2b06010505070101") {
         if critical || !_x_aia_valid(b,value) { return {"ok":false} }
      }
      ;; Preserve bounded CRL scope data for the revocation verifier, which
      ;; compares certificate distribution points against CRL issuing scope.
      if _x_oid(b,oid,"551d1f") {
         def points=_x_distribution_points(b,value)
         if !points.get("ok",false) { return {"ok":false} }
         cert["crl_distribution_points_present"]=true
         cert["crl_distribution_points"]=points["points"]
      }
      if _x_oid(b,oid,"551d2e") {
         def points=_x_distribution_points(b,value)
         if !points.get("ok",false) { return {"ok":false} }
         cert["freshest_crl_present"]=true
         cert["freshest_crl_points"]=points["points"]
      }
      ;; SubjectKeyIdentifier is required to be noncritical by RFC 5280 and
      ;; is not otherwise consumed here. Do not treat it as a supported
      ;; critical extension merely because its OID is familiar.
      def known = _x_oid(b,oid,"551d13") || _x_oid(b,oid,"551d0f") || _x_oid(b,oid,"551d11")
      || _x_oid(b,oid,"551d25") || _x_oid(b,oid,"551d1e") || _x_oid(b,oid,"551d1f") || _x_oid(b,oid,"551d2e")
      if critical && !known { return {"ok":false} }
      ;; NameConstraints and PolicyConstraints are defined as critical in
      ;; RFC 5280. This verifier does not implement policy-tree processing.
      if _x_oid(b,oid,"551d1e") && !critical { return {"ok":false} }
      if _x_oid(b,oid,"551d24") { return {"ok":false} }
      if _x_oid(b,oid,"551d0e") {
         if critical { return {"ok":false} }
         def ski=_x_tlv(b,value["off"],value["next"],4)
         if !ski["ok"] || ski["len"]==0 || ski["next"]!=value["next"] { return {"ok":false} }
         cert["ski_present"]=true
         cert["ski"]=_x_copy(b,ski["off"],ski["len"])
      }
      if _x_oid(b,oid,"551d23") {
         if critical { return {"ok":false} }
         def aki=_x_tlv(b,value["off"],value["next"],48)
         if !aki["ok"] || aki["next"]!=value["next"] || aki["len"]==0 { return {"ok":false} }
         mut q=aki["off"]
         mut previous_rank=-1
         mut fields=0
         while q<aki["next"] {
            def field=x509_der_tlv(b,q,aki["next"])
            if !field["ok"] || (field["tag"]!=128 && field["tag"]!=161 && field["tag"]!=130) { return {"ok":false} }
            def rank=field["tag"]==128?0:(field["tag"]==161?1:2)
            if rank<=previous_rank { return {"ok":false} }
            previous_rank=rank
            if field["tag"]==128 && field["len"]==0 { return {"ok":false} }
            if field["tag"]==161 && field["len"]==0 { return {"ok":false} }
            if field["tag"]==130 && (field["len"]==0 || field["len"]>20 || (_xbyte(b,field["off"])&128)!=0) { return {"ok":false} }
            fields+=1
            q=field["next"]
         }
         if fields==0 { return {"ok":false} }
         cert["aki_present"]=true
      }
      if _x_oid(b,oid,"551d13") {
         def bc = _x_tlv(b,value["off"],value["next"],48)
         if !bc["ok"] || bc["next"]!=value["next"] { return {"ok":false} }
         mut r = bc["off"]
         mut is_ca=false
         mut path_len=-1
         if r < bc["next"] {
            def ca = x509_der_tlv(b,r,bc["next"])
            if ca["ok"] && ca["tag"] == 1 {
               ;; cA has DEFAULT FALSE, which DER encodes by omitting it.
               ;; If present it must therefore be canonical TRUE.
               if ca["len"]!=1 || _xbyte(b,ca["off"])!=255 { return {"ok":false} }
               is_ca=true
               r=ca["next"]
            }
         }
         if r < bc["next"] {
            def pl = _x_tlv(b,r,bc["next"],2)
            if !is_ca || !pl["ok"] || pl["next"]!=bc["next"] || pl["len"]==0 ||
            (_xbyte(b,pl["off"])&128)!=0 || pl["len"]>4 { return {"ok":false} }
            mut n=0
            mut k=0
            while k < pl["len"] {
               n=n*256+_xbyte(b,pl["off"]+k)
               k+=1
            }
            path_len=n
         }
         cert["is_ca"]=is_ca
         cert["path_len"]=path_len
         cert["has_basic_constraints"]=true
         if is_ca && !critical { return {"ok":false} }
      }
      if _x_oid(b,oid,"551d0f") {
         def ku = _x_tlv(b,value["off"],value["next"],3)
         if !ku["ok"] || ku["next"]!=value["next"] || ku["len"]<2 || ku["len"]>3 { return {"ok":false} }
         def unused=_xbyte(b,ku["off"])
         def first_bits=_xbyte(b,ku["off"]+1)
         if unused<0 || unused>7 || first_bits==0 { return {"ok":false} }
         if ku["len"]==2 {
            if unused>0 && ((first_bits & ((1<<unused)-1))!=0 || (first_bits & (1<<unused))==0) { return {"ok":false} }
            if unused==0 && (first_bits&1)==0 { return {"ok":false} }
         } else {
            ;; KeyUsage defines exactly one bit in its second octet
            ;; (decipherOnly, bit 8); DER omits every trailing zero bit.
            if unused!=7 || _xbyte(b,ku["off"]+2)!=128 { return {"ok":false} }
         }
         cert["has_key_usage"]=true
         cert["digital_signature"]=((first_bits >> 7) & 1) == 1
         cert["key_cert_sign"]=((first_bits >> 2) & 1) == 1
         cert["crl_sign"]=((first_bits >> 1) & 1) == 1
      }
      if _x_oid(b,oid,"551d25") {
         def eku = _x_tlv(b,value["off"],value["next"],48)
         if !eku["ok"] || eku["next"] != value["next"] || eku["len"] == 0 { return {"ok":false} }
         mut q=eku["off"]
         mut server_auth=false
         mut any_eku=false
         while q<eku["next"] {
            def purpose=x509_der_tlv(b,q,eku["next"])
            if !_x_oid_canonical(b,purpose) { return {"ok":false} }
            if _x_oid(b,purpose,"2b06010505070301") { server_auth=true }
            if _x_oid(b,purpose,"551d2500") { any_eku=true }
            q=purpose["next"]
         }
         cert["extended_key_usage_present"]=true
         cert["server_auth"]=server_auth
         cert["any_extended_key_usage"]=any_eku
      }
      if _x_oid(b,oid,"551d11") {
         def names = _x_tlv(b,value["off"],value["next"],48)
         if !names["ok"] || names["next"]!=value["next"] || names["len"]==0 { return {"ok":false} }
         mut r=names["off"]
         mut dns=[]
         mut ips=[]
         mut emails=[]
         mut directory_names=[]
         mut count=0
         mut general_name_count=0
         while r < names["next"] {
            def gn=x509_der_tlv(b,r,names["next"])
            if !gn["ok"] { return {"ok":false} }
            if gn["tag"]!=160 && gn["tag"]!=129 && gn["tag"]!=130 && gn["tag"]!=163 &&
            gn["tag"]!=164 && gn["tag"]!=165 && gn["tag"]!=134 && gn["tag"]!=135 && gn["tag"]!=136 {
               return {"ok":false}
            }
            general_name_count+=1
            if general_name_count>X509_MAX_SAN { return {"ok":false} }
            if gn["tag"] == 130 {
               if count>=X509_MAX_SAN { return {"ok":false} }
               def dns_name=_x_copy(b,gn["off"],gn["len"])
               if !_x_dns_name_valid(dns_name) { return {"ok":false} }
               dns=dns.append(dns_name)
               count+=1
            }
            if gn["tag"] == 135 {
               ;; RFC 5280 iPAddress SAN values are exactly a 4-byte IPv4
               ;; address or a 16-byte IPv6 address. Keep malformed lengths
               ;; from surviving parsing and being treated as an absent name
               ;; during hostname matching.
               if count>=X509_MAX_SAN || (gn["len"]!=4 && gn["len"]!=16) { return {"ok":false} }
               ips=ips.append(_x_copy(b,gn["off"],gn["len"]))
               count+=1
            }
            if gn["tag"] == 129 {
               if count>=X509_MAX_SAN { return {"ok":false} }
               def email=_x_copy(b,gn["off"],gn["len"])
               if !_x_ia5_text_valid(email) { return {"ok":false} }
               emails=emails.append(email)
               count+=1
            }
            if gn["tag"] == 164 {
               if count>=X509_MAX_SAN || !_x_dn_name_valid(b,gn["off"],gn["next"]) { return {"ok":false} }
               directory_names=directory_names.append(_x_copy(b,gn["off"],gn["len"]))
               count+=1
            }
            if gn["tag"] == 134 {
               if !_x_ia5_text_valid(_x_copy(b,gn["off"],gn["len"])) { return {"ok":false} }
            }
            r=gn["next"]
         }
         cert["san_present"]=true
         cert["san_critical"]=critical
         cert["san_dns"]=dns
         cert["san_ip"]=ips
         cert["san_email"]=emails
         cert["san_directory_names"]=directory_names
      }
      if _x_oid(b,oid,"551d1e") {
         ;; RFC 5280 NameConstraints. Keep DNS, rfc822Name and iPAddress subtrees;
         ;; unsupported GeneralName forms fail closed even when noncritical.
         def nc=_x_tlv(b,value["off"],value["next"],48)
         if !nc["ok"] || nc["next"]!=value["next"] { return {"ok":false} }
         mut permitted_dns=[]
         mut excluded_dns=[]
         mut permitted_ip=[]
         mut excluded_ip=[]
         mut permitted_email=[]
         mut excluded_email=[]
         mut permitted_directory=[]
         mut excluded_directory=[]
         mut nr=nc["off"]
         mut seen_permitted=false
         mut seen_excluded=false
         while nr<nc["next"] {
            def group=x509_der_tlv(b,nr,nc["next"])
            if !group["ok"] || (group["tag"]!=160 && group["tag"]!=161) { return {"ok":false} }
            def is_permitted=group["tag"]==160
            if (is_permitted && seen_permitted) || (!is_permitted && seen_excluded) { return {"ok":false} }
            if is_permitted { seen_permitted=true } else { seen_excluded=true }
            mut sr=group["off"]
            mut subtree_count=0
            while sr<group["next"] {
               def subtree=_x_tlv(b,sr,group["next"],48)
               if !subtree["ok"] { return {"ok":false} }
               def base=x509_der_tlv(b,subtree["off"],subtree["next"])
               if !base["ok"] || (base["tag"]==129 || base["tag"]==130) && base["len"]==0 { return {"ok":false} }
               ;; Minimum/maximum bounds are not supported. Reject them rather
               ;; than silently applying a weaker subtree constraint.
               if base["next"]!=subtree["next"] { return {"ok":false} }
               if base["tag"]==130 {
                  def dns_constraint=_x_copy(b,base["off"],base["len"])
                  ;; dNSName constraints use a DNS host/domain base; leading
                  ;; dots are defined for URI and mail-domain constraints,
                  ;; not for dNSName (RFC 5280 §4.2.1.10).
                  if dns_constraint.len==0 || int(dns_constraint.get(0,0))==46 ||
                  int(dns_constraint.get(dns_constraint.len-1,0))==46 || !_x_dns_name_valid(dns_constraint) { return {"ok":false} }
                  if is_permitted { permitted_dns=permitted_dns.append(dns_constraint) }
                  else { excluded_dns=excluded_dns.append(dns_constraint) }
               } elif base["tag"]==135 {
                  if base["len"]!=8 && base["len"]!=32 { return {"ok":false} }
                  if is_permitted { permitted_ip=permitted_ip.append(_x_copy(b,base["off"],base["len"])) }
                  else { excluded_ip=excluded_ip.append(_x_copy(b,base["off"],base["len"])) }
               } elif base["tag"]==129 {
                  if !_x_ia5_text_valid(_x_copy(b,base["off"],base["len"])) { return {"ok":false} }
                  if is_permitted { permitted_email=permitted_email.append(_x_copy(b,base["off"],base["len"])) }
                  else { excluded_email=excluded_email.append(_x_copy(b,base["off"],base["len"])) }
               } elif base["tag"]==164 {
                  if !_x_dn_name_valid(b,base["off"],base["next"]) { return {"ok":false} }
                  if is_permitted { permitted_directory=permitted_directory.append(_x_copy(b,base["off"],base["len"])) }
                  else { excluded_directory=excluded_directory.append(_x_copy(b,base["off"],base["len"])) }
               } else { return {"ok":false} }
               subtree_count+=1
               if subtree_count>X509_MAX_SAN { return {"ok":false} }
               sr=subtree["next"]
            }
            if subtree_count==0 { return {"ok":false} }
            nr=group["next"]
         }
         if !seen_permitted && !seen_excluded { return {"ok":false} }
         cert["name_constraints"]={"permitted_dns":permitted_dns,"excluded_dns":excluded_dns,
            "permitted_ip":permitted_ip,"excluded_ip":excluded_ip,
            "permitted_email":permitted_email,"excluded_email":excluded_email,
            "permitted_directory":permitted_directory,"excluded_directory":excluded_directory}
      }
      p=ext["next"]
   }
   if cert.get("name_constraints",nil)!=nil && !cert.get("is_ca",false) { return {"ok":false} }
   cert
}

fn x509_parse_der(any der) dict {
   if !(is_list(der) || is_bytes(der)) || der.len < 16 || der.len > X509_MAX_DER { return {"ok":false,"error":NET_EINVAL} }
   if !_x_der_valid(der,0,der.len,0) { return {"ok":false,"error":NET_EBADRESP} }
   def outer = _x_tlv(der,0,der.len,48)
   if !outer["ok"] || outer["next"] != der.len { return {"ok":false,"error":NET_EBADRESP} }
   def tbs = _x_tlv(der,outer["off"],outer["next"],48)
   if !tbs["ok"] { return {"ok":false,"error":NET_EBADRESP} }
   mut p = tbs["off"]
   mut version = 0
   def first = x509_der_tlv(der,p,tbs["next"])
   if first["ok"] && first["tag"] == 160 {
      def vi = _x_tlv(der,first["off"],first["next"],2)
      if !vi["ok"] || vi["len"] != 1 { return {"ok":false,"error":NET_EBADRESP} }
      version = _xbyte(der,vi["off"])
      p = first["next"]
   }
   if version < 0 || version > 2 { return {"ok":false,"error":NET_EPROTO} }
   def serial = _x_tlv(der,p,tbs["next"],2)
   if !serial["ok"] || serial["len"] == 0 || serial["len"]>20 || (_xbyte(der,serial["off"]) & 128) != 0 { return {"ok":false,"error":NET_EBADRESP} }
   if serial["len"] > 1 && _xbyte(der,serial["off"]) == 0 && (_xbyte(der,serial["off"]+1) & 128) == 0 { return {"ok":false,"error":NET_EBADRESP} }
   mut serial_nonzero=false
   mut serial_i=0
   while serial_i<serial["len"] { if _xbyte(der,serial["off"]+serial_i)!=0 { serial_nonzero=true } serial_i+=1 }
   if !serial_nonzero { return {"ok":false,"error":NET_EBADRESP} }
   p = serial["next"]
   def salg = _x_tlv(der,p,tbs["next"],48)
   if !salg["ok"] { return {"ok":false,"error":NET_EBADRESP} }
   def aoid = _x_tlv(der,salg["off"],salg["next"],6)
   if !aoid["ok"] { return {"ok":false,"error":NET_EBADRESP} }
   p = salg["next"]
   def issuer = _x_tlv(der,p,tbs["next"],48)
   def validity = _x_tlv(der,issuer["next"],tbs["next"],48)
   def valid = _x_parse_validity(der,validity)
   def subject = _x_tlv(der,validity["next"],tbs["next"],48)
   def spki = _x_tlv(der,subject["next"],tbs["next"],48)
   if !issuer["ok"] || !subject["ok"] || !valid["ok"] || !spki["ok"] { return {"ok":false,"error":NET_EBADRESP} }
   def subject_emails=_x_subject_emails(der,subject)
   if !subject_emails.get("ok",false) { return {"ok":false,"error":NET_EBADRESP} }
   def pk = _x_spki(der,spki)
   if !pk["ok"] { return {"ok":false,"error":NET_EPROTO} }
   mut ex = spki["next"]
   mut ext_wrapper={"ok":false}
   while ex < tbs["next"] {
      def opt = x509_der_tlv(der,ex,tbs["next"])
      if !opt["ok"] { return {"ok":false,"error":NET_EBADRESP} }
      if opt["tag"] == 163 {
         if version != 2 { return {"ok":false,"error":NET_EPROTO} }
         if ext_wrapper["ok"] { return {"ok":false,"error":NET_EBADRESP} }
         ext_wrapper=opt
         ex=opt["next"]
         if ex != tbs["next"] { return {"ok":false,"error":NET_EBADRESP} }
         break
      }
      if opt["tag"] == 129 || opt["tag"] == 130 {
         if version < 1 { return {"ok":false,"error":NET_EPROTO} }
         if opt["len"]<1 || _xbyte(der,opt["off"])>7 { return {"ok":false,"error":NET_EBADRESP} }
         def unused=_xbyte(der,opt["off"])
         if opt["len"]==1 && unused!=0 { return {"ok":false,"error":NET_EBADRESP} }
         if unused>0 && (_xbyte(der,opt["next"]-1) & ((1<<unused)-1))!=0 { return {"ok":false,"error":NET_EBADRESP} }
      } else { return {"ok":false,"error":NET_EBADRESP} }
      ex = opt["next"]
   }
   def sig_alg=_x_signature_algorithm(der,salg)
   if sig_alg=="" { return {"ok":false,"error":NET_EPROTO} }
   def outeralg = _x_tlv(der,tbs["next"],outer["next"],48)
   def bit = _x_tlv(der,outeralg["next"],outer["next"],3)
   if !outeralg["ok"] || !bit["ok"] || bit["next"] != outer["next"] || bit["len"] < 1 || _xbyte(der,bit["off"]) != 0 { return {"ok":false,"error":NET_EBADRESP} }
   if !_x_eq(der,salg["start"],salg["next"]-salg["start"],der,outeralg["start"],outeralg["next"]-outeralg["start"]) { return {"ok":false,"error":NET_EBADRESP} }
   mut cert = {"ok":true,"der":der,"tbs":_x_copy(der,outer["off"],tbs["next"]-outer["off"]),
      "issuer":_x_copy(der,issuer["start"],issuer["next"]-issuer["start"]),
      "subject":_x_copy(der,subject["start"],subject["next"]-subject["start"]),
      "sig_alg":sig_alg,"sig":_x_copy(der,bit["off"]+1,bit["len"]-1),"pubkey_alg":pk["alg"],
      "pubkey":pk,"serial":_x_copy(der,serial["off"],serial["len"]),
      "not_before":valid["not_before"],"not_after":valid["not_after"],
      "is_ca":false,"path_len":-1,"has_key_usage":false,"key_cert_sign":false,
      "digital_signature":false,"crl_sign":false,"extended_key_usage_present":false,"server_auth":false,
      "any_extended_key_usage":false,"ski_present":false,"aki_present":false,
      "san_present":false,"san_critical":false,"san_dns":[],"san_ip":[],"san_email":[],
      "san_directory_names":[],
      "crl_distribution_points_present":false,"freshest_crl_present":false,
      "subject_email":subject_emails.get("emails",[])}
   if ext_wrapper["ok"] { cert = _x_extensions(der,ext_wrapper,cert) }
   if !cert["ok"] { return {"ok":false,"error":NET_EBADRESP} }
   if cert.get("key_cert_sign",false) && !cert.get("is_ca",false) { return {"ok":false,"error":NET_EBADRESP} }
   if subject["len"]==0 && (!cert.get("san_present",false) || !cert.get("san_critical",false)) { return {"ok":false,"error":NET_EBADRESP} }
   cert
}

fn _x_ascii_lower(int c) int {
   if c >= 65 && c <= 90 { return c + 32 }
   c
}

fn _x_ipv4_host(str host) list<int> {
   def parts=split(host,".")
   if parts.len != 4 { return [] }
   mut out=list(4)
   mut i=0
   while i<4 {
      def p=to_str(parts.get(i))
      if p.len == 0 || p.len > 3 { return [] }
      mut n=0
      mut j=0
      while j<p.len {
         def c=load8(p,j)
         if c<48 || c>57 { return [] }
         n=n*10+c-48
         j+=1
      }
      if n < 0 || n > 255 { return [] }
      out[i]=n
      i+=1
   }
   out
}

fn _x_ip_eq(any a, any b) bool {
   if a.len != b.len { return false }
   mut i=0
   while i<a.len {
      if (int(a[i]) & 255) != (int(b[i]) & 255) { return false }
      i+=1
   }
   true
}

;; A SAN dNSName with one trailing root dot compares like the bare name.
fn _x_strip_root_dot(any pat) any {
   if pat.len > 1 && _xbyte(pat, pat.len - 1) == 46 { return _x_copy(pat, 0, pat.len - 1) }
   pat
}

fn _x_dns_eq(any pat, str host) bool {
   if pat.len == 0 || host.len == 0 { return false }
   mut i = 0
   while i < pat.len {
      if pat[i] == 0 { return false }
      i += 1
   }
   if pat.len >= 2 && pat[0] == 42 && pat[1] == 46 {
      mut dots = 0
      i = 1
      while i < pat.len {
         if pat[i] == 46 { dots += 1 }
         i += 1
      }
      if dots < 2 || host.len <= pat.len - 1 { return false }
      def start = host.len - (pat.len - 1)
      if start == 0 { return false }
      i = 0
      while i < start {
         if load8(host,i) == 46 { return false }
         i += 1
      }
      i = 1
      while i < pat.len {
         if _x_ascii_lower(int(pat[i])) != _x_ascii_lower(load8(host,start+i-1)) { return false }
         i += 1
      }
      return true
   }
   if pat.len != host.len { return false }
   i = 0
   while i < pat.len {
      if _x_ascii_lower(int(pat[i])) != _x_ascii_lower(load8(host,i)) { return false }
      i += 1
   }
   true
}

fn x509_match_host(dict cert, str host_in) bool {
   if !cert["ok"] || host_in.len == 0 { return false }
   ;; Normalize: drop IPv6 brackets and one trailing root dot.
   mut host = host_in
   if host.len > 2 && load8(host, 0) == 91 && load8(host, host.len - 1) == 93 {
      host = _substr(host, 1, host.len - 1)
   }
   if host.len > 1 && load8(host, host.len - 1) == 46 { host = _substr(host, 0, host.len - 1) }
   if host.len == 0 || load8(host, host.len - 1) == 46 { return false }
   if cert["san_present"] {
      def v4=_x_ipv4_host(host)
      def v6=ipv6_parse(host)
      ;; RFC 6125: an IP literal matches only iPAddress SANs, never a DNS
      ;; name and never a wildcard.
      def is_ip = v4.len == 4 || v6.len == 16
      def names = cert["san_dns"]
      mut i = 0
      while !is_ip && i < names.len {
         if _x_dns_eq(_x_strip_root_dot(names.get(i)),host) { return true }
         i += 1
      }
      def ips=cert["san_ip"]
      i=0
      while i<ips.len {
         def candidate=ips.get(i)
         if v4.len==4 && candidate.len==4 && _x_ip_eq(v4,candidate) { return true }
         if v6.len==16 && candidate.len==16 && _x_ip_eq(v6,candidate) { return true }
         i+=1
      }
      return false
   }
   false
}

fn _x_dns_in_subtree(any subtree, any name) bool {
   if subtree.len==0 || name.len==0 { return false }
   mut start=0
   def strict=int(subtree[0])==46
   if strict { start=1 }
   if start>=subtree.len || name.len<subtree.len-start { return false }
   mut i=0
   while i<subtree.len-start {
      if _x_ascii_lower(int(subtree[start+i]))!=_x_ascii_lower(int(name[name.len-(subtree.len-start)+i])) { return false }
      i+=1
   }
   if name.len==subtree.len-start { return !strict }
   int(name[name.len-(subtree.len-start)-1])==46
}

fn _x_ip_in_subtree(any subtree, any address) bool {
   if address.len*2!=subtree.len { return false }
   mut i=0
   while i<address.len {
      def mask=int(subtree[address.len+i]) & 255
      if ((int(address[i]) ^ int(subtree[i])) & mask)!=0 { return false }
      i+=1
   }
   true
}

fn _x_email_in_subtree(any subtree, any email) bool {
   if subtree.len==0 { return false }
   mut at=-1
   mut i=0
   while i<email.len {
      if int(email[i])==64 { if at>=0 { return false } at=i }
      i+=1
   }
   if at<=0 || at>=email.len-1 { return false }
   mut constraint_at=-1
   i=0
   while i<subtree.len {
      if int(subtree[i])==64 { if constraint_at>=0 { return false } constraint_at=i }
      i+=1
   }
   if constraint_at>=0 {
      if at!=constraint_at { return false }
      i=0
      while i<at { if int(email[i])!=int(subtree[i]) { return false } i+=1 }
      def constraint_domain=subtree.slice(constraint_at+1,subtree.len)
      def email_domain=email.slice(at+1,email.len)
      return _x_dns_exact(constraint_domain,email_domain)
   }
   def domain=email.slice(at+1,email.len)
   if int(subtree[0])==46 { return _x_dns_in_subtree(subtree,domain) }
   _x_dns_exact(subtree,domain)
}

fn _x_dns_exact(any a, any b) bool {
   if a.len==0 || a.len!=b.len { return false }
   mut i=0
   while i<a.len {
      if _x_ascii_lower(int(a[i]))!=_x_ascii_lower(int(b[i])) { return false }
      i+=1
   }
   true
}

fn _x_constraints_allow(dict ca, dict child) bool {
   def nc=ca.get("name_constraints",nil)
   if nc==nil { return true }
   def dns=child.get("san_dns",[])
   def ips=child.get("san_ip",[])
   mut emails=child.get("san_email",[])
   ;; RFC 5280 §4.2.1.10 applies rfc822Name constraints to the legacy
   ;; emailAddress DN attribute when subjectAltName is absent.
   if !child.get("san_present",false) {
      emails=emails+child.get("subject_email",[])
   }
   def pd=nc.get("permitted_dns",[])
   def ed=nc.get("excluded_dns",[])
   def pi=nc.get("permitted_ip",[])
   def ei=nc.get("excluded_ip",[])
   def pe=nc.get("permitted_email",[])
   def ee=nc.get("excluded_email",[])
   mut i=0
   while i<dns.len {
      def name=dns.get(i)
      ;; A wildcard SAN denotes a set of possible DNS identities. Applying a
      ;; subtree check to the literal asterisk is ambiguous, so constrained
      ;; paths fail closed instead of treating the wildcard as one hostname.
      mut has_wildcard=false
      mut wi=0
      while wi<name.len { if int(name[wi])==42 { has_wildcard=true } wi+=1 }
      if has_wildcard { return false }
      mut matched=pd.len==0
      mut j=0
      while j<pd.len {
         if _x_dns_in_subtree(pd.get(j),name) { matched=true }
         j+=1
      }
      if !matched { return false }
      j=0
      while j<ed.len {
         if _x_dns_in_subtree(ed.get(j),name) { return false }
         j+=1
      }
      i+=1
   }
   i=0
   while i<ips.len {
      def address=ips.get(i)
      mut matched=pi.len==0
      mut j=0
      while j<pi.len {
         if _x_ip_in_subtree(pi.get(j),address) { matched=true }
         j+=1
      }
      if !matched { return false }
      j=0
      while j<ei.len {
         if _x_ip_in_subtree(ei.get(j),address) { return false }
         j+=1
      }
      i+=1
   }
   i=0
   while i<emails.len {
      def email=emails.get(i)
      mut matched=pe.len==0
      mut j=0
      while j<pe.len { if _x_email_in_subtree(pe.get(j),email) { matched=true } j+=1 }
      if !matched { return false }
      j=0
      while j<ee.len { if _x_email_in_subtree(ee.get(j),email) { return false } j+=1 }
      i+=1
   }
   if !_x_dn_constraints_allow(nc.get("permitted_directory",[]),nc.get("excluded_directory",[]),
      child.get("subject",[]),child.get("san_directory_names",[])) { return false }
   true
}

;; RFC 5280 skips constraints on a self-issued intermediate to allow CA key
;; rollover, while the target certificate remains constrained.
fn _x_path_constraints_allow(dict ca, dict child, int path_index) bool {
   if path_index>0 && net_bytes_eq(child.get("subject",[]),child.get("issuer",[])) { return true }
   _x_constraints_allow(ca,child)
}

fn _x_nonself_issued_ca_below(list chain, int ca_index) int {
   mut count=0
   mut i=1
   while i<ca_index && i<chain.len {
      def c=chain.get(i)
      if c.get("is_ca",false) && !net_bytes_eq(c.get("subject",[]),c.get("issuer",[])) { count+=1 }
      i+=1
   }
   count
}

fn _x_verify_sig(dict issuer, dict child) bool {
   def pk = issuer["pubkey"]
   def sig = child["sig"]
   def msg = child["tbs"]
   if child["sig_alg"] == "ed25519" && pk["alg"] == "ed25519" { return ed25519_verify(pk["point"],msg,sig) }
   if child["sig_alg"] == "ecdsa-sha256" && (pk["alg"] == "p256" || pk["alg"] == "p384" || pk["alg"] == "p521") { return ecdsa_verify_sec1(sha256_bytes(msg),sig,pk["point"],pk["alg"]) }
   if child["sig_alg"] == "ecdsa-sha384" && (pk["alg"] == "p256" || pk["alg"] == "p384" || pk["alg"] == "p521") { return ecdsa_verify_sec1(sha384_bytes(msg),sig,pk["point"],pk["alg"]) }
   if child["sig_alg"] == "ecdsa-sha512" && (pk["alg"] == "p256" || pk["alg"] == "p384" || pk["alg"] == "p521") { return ecdsa_verify_sec1(sha512_bytes(msg),sig,pk["point"],pk["alg"]) }
   if child["sig_alg"] == "rsa-sha256" && pk["alg"] == "rsa" { return rsa_pkcs1_v15_verify(msg,sig,bytes_to_long(pk["e"]),bytes_to_long(pk["n"]),"sha256") }
   if child["sig_alg"] == "rsa-sha384" && pk["alg"] == "rsa" { return rsa_pkcs1_v15_verify(msg,sig,bytes_to_long(pk["e"]),bytes_to_long(pk["n"]),"sha384") }
   if child["sig_alg"] == "rsa-pss-sha256" && _x_pss_key_allows(pk,"sha256",32) {
      return rsa_pss_verify(msg,sig,bytes_to_long(pk["e"]),bytes_to_long(pk["n"]),"sha256",32)
   }
   if child["sig_alg"] == "rsa-pss-sha384" && _x_pss_key_allows(pk,"sha384",48) { return rsa_pss_verify(msg,sig,bytes_to_long(pk["e"]),bytes_to_long(pk["n"]),"sha384",48) }
   if child["sig_alg"] == "rsa-pss-sha512" && _x_pss_key_allows(pk,"sha512",64) { return rsa_pss_verify(msg,sig,bytes_to_long(pk["e"]),bytes_to_long(pk["n"]),"sha512",64) }
   false
}

;; Verify an already parsed CRL with an issuer certificate. This does not
;; decide CRL freshness or certificate revocation; x509_crl owns those checks.
fn x509_crl_signature_valid(dict issuer, dict crl) bool {
   if !issuer.get("ok",false) || !issuer.get("is_ca",false) ||
   (issuer.get("has_key_usage",false) && !issuer.get("crl_sign",false)) ||
   !_x_certificate_key_allowed(issuer) { return false }
   def tbs=crl.get("tbs",[])
   mut contiguous=bytes(tbs.len)
   mut i=0
   while i<tbs.len { contiguous=bytes_set(contiguous,i,int(tbs.get(i,0))&255) i+=1 }
   def signed={"sig_alg":crl.get("signature_alg",""),"sig":crl.get("signature",[]),"tbs":contiguous}
   _x_verify_sig(issuer,signed)
}

fn _x_same_public_key(dict a, dict b) bool {
   if a["alg"] != b["alg"] { return false }
   if a["alg"] == "rsa" {
      ;; SPKI parsing preserves RSA integers as DER byte lists; bigint_eq
      ;; accepts bigint operands, and treats unrelated list pointers as zero.
      return net_bytes_eq(a["n"],b["n"]) && net_bytes_eq(a["e"],b["e"])
   }
   if a["alg"] == "rsa-pss" {
      return net_bytes_eq(a["n"],b["n"]) && net_bytes_eq(a["e"],b["e"]) &&
      a.get("pss_restricted",false)==b.get("pss_restricted",false) &&
      a.get("pss_hash","")==b.get("pss_hash","") && a.get("pss_mgf_hash","")==b.get("pss_mgf_hash","") &&
      int(a.get("pss_salt_min",0))==int(b.get("pss_salt_min",0)) && int(a.get("pss_trailer",1))==int(b.get("pss_trailer",1))
   }
   net_bytes_eq(a["point"],b["point"])
}

fn _x_certificate_key_allowed(dict cert) bool {
   ;; Enforce RFC 5280 key-identifier profile requirements during path
   ;; validation. Keep x509_parse_der structural so callers can inspect
   ;; otherwise parseable certificates without silently changing their data.
   if cert.get("ski_present",nil)!=nil && cert.get("is_ca",false) && !cert.get("ski_present",false) { return false }
   if cert.get("aki_present",nil)!=nil &&
   !net_bytes_eq(cert.get("subject",[]),cert.get("issuer",[])) && !cert.get("aki_present",false) { return false }
   def pk=cert.get("pubkey",{})
   if pk.get("alg","")=="rsa" || pk.get("alg","")=="rsa-pss" {
      return _x_rsa_public_key_allowed(pk.get("n",[]),pk.get("e",[]))
   }
   true
}

;; Roots indexed under this certificate's subject and issuer, without
;; duplicates (a self-issued root appears under both keys).
fn _x_root_candidates(dict index, dict c) list {
   def by_subject = index.get(bytes_to_hex(c.get("subject",[])), [])
   if net_bytes_eq(c["subject"], c["issuer"]) { return by_subject }
   def by_issuer = index.get(bytes_to_hex(c.get("issuer",[])), [])
   mut out = []
   mut i = 0
   while i < by_subject.len {
      out = out.append(by_subject.get(i))
      i += 1
   }
   i = 0
   while i < by_issuer.len {
      out = out.append(by_issuer.get(i))
      i += 1
   }
   out
}

fn _x_server_eku_allowed(dict cert) bool {
   !bool(cert.get("extended_key_usage_present",false)) ||
   bool(cert.get("server_auth",false)) || bool(cert.get("any_extended_key_usage",false))
}

fn _x_verify_ordered_chain(list chain, list roots, str host, int now, str purpose) dict {
   if chain.len == 0 || chain.len > X509_MAX_CHAIN { return {"ok":false,"error":NET_EINVAL} }
   if purpose!="any" && purpose!="tls_server" { return {"ok":false,"error":NET_EINVAL} }
   if now == 0 { now = wallclock.unix() }
   ;; An empty root list means the cached, pre-indexed system store.
   mut trust = roots
   mut index = dict(0)
   if trust.len == 0 {
      trust = x509_load_system_roots()
      index = _x_system_root_index
   } else {
      index = x509_root_index(trust)
   }
   mut i = 0
   mut verified_anchor={}
   while i < chain.len {
      def c = chain.get(i)
      if !c["ok"] || now < c["not_before"] || now > c["not_after"] { return {"ok":false,"error":NET_EPROTO} }
      if !_x_certificate_key_allowed(c) { return {"ok":false,"error":NET_EPROTO} }
      ;; RFC 5280 path validation is independent of service identity. Callers
      ;; that provide a host request the additional RFC 6125 name check; an
      ;; empty host is used by validators that check a chain without a target.
      if i == 0 && host.len>0 && !x509_match_host(c,host) { return {"ok":false,"error":NET_EPROTO} }
      if purpose=="tls_server" &&
      ((i == 0 && bool(c.get("has_key_usage",false)) && !bool(c.get("digital_signature",false))) ||
         !_x_server_eku_allowed(c)) {
         return {"ok":false,"error":NET_EPROTO}
      }
      ;; Every CA constraint applies to every subordinate certificate, not
      ;; only to its direct child in the presented chain.
      mut ancestor=i+1
      while ancestor<chain.len {
         if !_x_path_constraints_allow(chain.get(ancestor),c,i) { return {"ok":false,"error":NET_EPROTO} }
         ancestor+=1
      }
      if i + 1 < chain.len {
         def parent = chain.get(i+1)
         if !net_bytes_eq(c["issuer"],parent["subject"]) { return {"ok":false,"error":NET_EPROTO} }
         if !parent["is_ca"] || (parent["has_key_usage"] && !parent["key_cert_sign"]) || !_x_verify_sig(parent,c) { return {"ok":false,"error":NET_EPROTO} }
         if parent["path_len"] >= 0 && _x_nonself_issued_ca_below(chain,i+1) > parent["path_len"] { return {"ok":false,"error":NET_EPROTO} }
      } else {
         ;; Only roots whose subject is this certificate's subject (an exact
         ;; or cross-signed anchor) or its issuer can establish trust.
         def candidates=_x_root_candidates(index,c)
         mut r=0
         mut trusted=false
         while !trusted && r<candidates.len {
            def root=candidates.get(r)
            if purpose=="tls_server" && !_x_server_eku_allowed(root) { r+=1 continue }
            mut names_ok=true
            mut ci=0
            while ci<chain.len && names_ok {
               names_ok=_x_path_constraints_allow(root,chain.get(ci),ci)
               ci+=1
            }
            if net_bytes_eq(c["der"],root["der"]) && root["is_ca"] && _x_certificate_key_allowed(root) &&
            (!root.get("has_key_usage",false) || root.get("key_cert_sign",false)) &&
            now>=root["not_before"] && now<=root["not_after"] && names_ok { trusted=true verified_anchor=root }
            ;; A cross-signed CA may stand in for a trusted root when the
            ;; system store holds the same subject and public key. Never let
            ;; the peer leaf itself take this shortcut: its subject and SPKI
            ;; are public data, so a self-signed copy would otherwise become
            ;; a trust anchor for any host. Only a CA below the leaf may use
            ;; it.
            if !trusted && i > 0 && c["is_ca"] && net_bytes_eq(c["subject"],root["subject"]) && root["is_ca"] && _x_certificate_key_allowed(root) &&
            (!root.get("has_key_usage",false) || root.get("key_cert_sign",false)) &&
            now>=root["not_before"] && now<=root["not_after"] &&
            names_ok &&
            (root["path_len"]<0 || _x_nonself_issued_ca_below(chain,chain.len)<=root["path_len"]) &&
            _x_same_public_key(c["pubkey"],root["pubkey"]) { trusted=true verified_anchor=root }
            if !trusted && net_bytes_eq(c["issuer"],root["subject"]) && root["is_ca"] && _x_certificate_key_allowed(root) && (!root["has_key_usage"] || root["key_cert_sign"]) &&
            now>=root["not_before"] && now<=root["not_after"] &&
            names_ok &&
            (root["path_len"]<0 || _x_nonself_issued_ca_below(chain,chain.len)<=root["path_len"]) && _x_verify_sig(root,c) { trusted=true verified_anchor=root }
            r+=1
         }
         if !trusted { return {"ok":false,"error":NET_ENOTFOUND} }
      }
      i += 1
   }
   {"ok":true,"error":NET_OK,"verified_chain":chain,"trust_anchor":verified_anchor}
}

fn _x_path_contains_der(list path, dict candidate) bool {
   mut i=0
   while i<path.len {
      if net_bytes_eq(path.get(i,{}).get("der",[]),candidate.get("der",[])) { return true }
      i+=1
   }
   false
}

fn x509_verify_chain_with_roots(list chain, list roots, str host, int now=0, str purpose="any") dict {
   if chain.len==0 || chain.len>X509_MAX_CHAIN { return {"ok":false,"error":NET_EINVAL} }
   ;; First honor a caller-supplied ordered path. If it fails, build bounded
   ;; alternate paths from the presented intermediates by matching issuer to
   ;; subject. This handles cross-signs, irrelevant or expired extras, and
   ;; unordered intermediate lists without making an optional certificate
   ;; mandatory to every path.
   def ordered=_x_verify_ordered_chain(chain,roots,host,now,purpose)
   if ordered.get("ok",false) || chain.len==1 { return ordered }
   mut queue=[[chain.get(0,{})]]
   mut head=0
   mut attempts=0
   while head<queue.len && attempts<256 {
      def path=queue.get(head,[])
      head+=1
      attempts+=1
      def result=_x_verify_ordered_chain(path,roots,host,now,purpose)
      if result.get("ok",false) { return result }
      if path.len<X509_MAX_CHAIN {
         def tail=path.get(path.len-1,{})
         mut i=1
         while i<chain.len && queue.len<256 {
            def candidate=chain.get(i,{})
            if candidate.get("ok",false) && candidate.get("is_ca",false) &&
            net_bytes_eq(tail.get("issuer",[]),candidate.get("subject",[])) &&
            !_x_path_contains_der(path,candidate) {
               ;; list.append mutates its receiver. Clone before extending so
               ;; sibling search branches keep independent certificate paths.
               def next_path=clone(path)
               queue=queue.append(next_path.append(candidate))
            }
            i+=1
         }
      }
   }
   ordered
}

fn x509_verify_chain(list chain, str host, int now=0) dict {
   x509_verify_chain_with_roots(chain,[],host,now)
}

fn x509_pem_certificates(str pem) list<list<int>> {
   mut out=[]
   mut active=false
   mut enc=""
   def lines=split(pem,"\n")
   mut i=0
   while i<lines.len {
      def line=strip(to_str(lines.get(i)))
      if line == "-----BEGIN CERTIFICATE-----" {
         active=true
         enc=""
      }
      if line == "-----END CERTIFICATE-----" && active {
         if _x_b64_valid(enc) {
            def der=_x_b64_decode(enc)
            if is_list(der) && der.len>0 && der.len<=X509_MAX_DER { out=out.append(der) }
         }
         active=false
         enc=""
      }
      if active && !startswith(line,"-") { enc=enc+line }
      i+=1
   }
   out
}

fn _x_b64_valid(str s) bool {
   if s.len==0 || s.len%4!=0 { return false }
   mut pad=0
   if load8(s,s.len-1)==61 { pad+=1 }
   if s.len>1 && load8(s,s.len-2)==61 { pad+=1 }
   if pad>2 { return false }
   mut i=0
   while i<s.len-pad {
      def c=load8(s,i)
      if !((c>=65 && c<=90) || (c>=97 && c<=122) || (c>=48 && c<=57) || c==43 || c==47) { return false }
      i+=1
   }
   while i<s.len {
      if load8(s,i)!=61 { return false }
      i+=1
   }
   true
}

fn _x_b64_digit(int c) int {
   if c >= 65 && c <= 90 { return c - 65 }
   if c >= 97 && c <= 122 { return c - 97 + 26 }
   if c >= 48 && c <= 57 { return c - 48 + 52 }
   if c == 43 { return 62 }
   if c == 47 { return 63 }
   -1
}

fn _x_b64_decode(str s) list<int> {
   ;; Keep trust-anchor decoding self-contained: the PEM reader must work even
   ;; when core.os.net is imported without the root `core` facade.
   if s.len > (X509_MAX_DER / 3 + 1) * 4 || !_x_b64_valid(s) { return [] }
   mut out = []
   mut i = 0
   while i < s.len {
      def a = _x_b64_digit(load8(s, i))
      def b = _x_b64_digit(load8(s, i + 1))
      if a < 0 || b < 0 { return [] }
      out = out.append(((a << 2) | (b >> 4)) & 255)
      if load8(s, i + 2) != 61 {
         def c = _x_b64_digit(load8(s, i + 2))
         if c < 0 { return [] }
         out = out.append(((b << 4) | (c >> 2)) & 255)
         if load8(s, i + 3) != 61 {
            def d = _x_b64_digit(load8(s, i + 3))
            if d < 0 { return [] }
            out = out.append(((c << 6) | d) & 255)
         } elif (c & 3) != 0 { return [] }
      } elif (b & 15) != 0 { return [] }
      i += 4
   }
   out
}

mut _x_system_roots = []
mut _x_system_roots_loaded = false
mut _x_system_root_index = dict(16)

fn _x_append_pem_roots(list<dict> roots, str pem) list<dict> {
   mut out = roots
   def ders = x509_pem_certificates(pem)
   mut j = 0
   while j < ders.len {
      def c = x509_parse_der(ders.get(j))
      if c["ok"] { out = out.append(c) }
      j += 1
   }
   out
}

fn _x_append_pem_file(list<dict> roots, str path) list<dict> {
   match file_read(path) {
      ok(pem) -> { return _x_append_pem_roots(roots, pem) }
      err(_) -> { return roots }
   }
}

;; Every certificate file in an OpenSSL-style directory (hashed links, .pem
;; and .crt files). Entries that do not hold PEM certificates add nothing.
fn _x_append_pem_dir(list<dict> roots, str dir) list<dict> {
   mut out = roots
   def names = list_dir(dir)
   mut i = 0
   while i < names.len {
      def name = to_str(names.get(i))
      if name.len > 0 && load8(name, 0) != 46 {
         out = _x_append_pem_file(out, dir + "/" + name)
      }
      i += 1
   }
   out
}

;; Subject-keyed index of a root list: subject hex -> list of roots.
fn x509_root_index(list roots) dict {
   mut index = dict(16)
   mut i = 0
   while i < roots.len {
      def root = roots.get(i)
      def key = bytes_to_hex(root.get("subject",[]))
      index[key] = index.get(key, []).append(root)
      i += 1
   }
   index
}

;; Roots from an explicit PEM bundle file and/or colon-separated OpenSSL
;; certificate directories (either may be empty).
fn x509_load_roots(str cert_file, str cert_dirs) list<dict> {
   mut roots = []
   if cert_file.len > 0 { roots = _x_append_pem_file(roots, cert_file) }
   if cert_dirs.len > 0 {
      def parts = split(cert_dirs, ":")
      mut d = 0
      while d < parts.len {
         def dir = to_str(parts.get(d))
         if dir.len > 0 { roots = _x_append_pem_dir(roots, dir) }
         d += 1
      }
   }
   roots
}

;; The system trust store, parsed once per process: SSL_CERT_FILE and the
;; SSL_CERT_DIR entries when set, else the first distribution bundle that
;; parses, else /etc/ssl/certs/ as a directory.
fn x509_load_system_roots() list<dict> {
   if _x_system_roots_loaded { return _x_system_roots }
   def file = env("SSL_CERT_FILE")
   def dirs = env("SSL_CERT_DIR")
   mut roots = x509_load_roots(is_str(file) ? file : "", is_str(dirs) ? dirs : "")
   if roots.len == 0 {
      def paths = ["/etc/ssl/certs/ca-certificates.crt","/etc/pki/tls/certs/ca-bundle.crt","/etc/ssl/ca-bundle.pem","/etc/ssl/cert.pem","/usr/local/share/certs/ca-root-nss.crt"]
      mut i = 0
      while i < paths.len && roots.len == 0 {
         roots = _x_append_pem_file(roots, to_str(paths.get(i)))
         i += 1
      }
   }
   if roots.len == 0 { roots = _x_append_pem_dir(roots, "/etc/ssl/certs") }
   _x_system_roots = roots
   _x_system_root_index = x509_root_index(roots)
   _x_system_roots_loaded = true
   roots
}

;; Drop the cached store (tests, or after SSL_CERT_* changes).
fn x509_reset_system_roots() {
   _x_system_roots = []
   _x_system_root_index = dict(16)
   _x_system_roots_loaded = false
}
