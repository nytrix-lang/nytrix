;; Keywords: net x509 rfc5280 der certificate pem
;; Strict DER reader and bounded X.509 v3 certificate decoder.
;; This module deliberately stores exact DER slices for names and TBS bytes.
;; Chain checks compare issuer/subject DER exactly, enforce CA/key-usage and time
;; constraints, then verify signatures; peer identity comes from SAN only.
;; References:
;; - core.os.net
;; - RFC 5280
module core.os.net.x509(x509_der_tlv, x509_parse_der, x509_match_host,
   x509_verify_chain, x509_verify_chain_with_roots, x509_pem_certificates, x509_load_system_roots,
   x509_root_index, x509_reset_system_roots, x509_load_roots, x509_parse_time)
use core
use core.str (_substr)
use core.os.net.bytes (net_bytes_eq)
use core.str (split, strip, startswith)
use core.os
use core.os.time as wallclock
use core.os.net.err (NET_OK, NET_EINVAL, NET_EBADRESP, NET_EPROTO, NET_ENOTFOUND)
use core.os.net.socket (ipv6_parse)
use core.math.hash (sha256_bytes, sha384_bytes)
use core.math.bin (bytes_to_long)
use core.math.public_key.ecc.ecdsa (ecdsa_verify_der, ecdsa_verify_sec1)
use core.math.public_key.ecc.edwards (ed25519_verify)
use core.math.public_key.rsa.pkcs1_v15 (rsa_pkcs1_v15_verify)
use core.math.public_key.rsa.pss (rsa_pss_verify)

def X509_MAX_DER = 1048576
def X509_MAX_CHAIN = 8
def X509_MAX_SAN = 32

fn _xbyte(any b, int i) int {
   if i < 0 || i >= b.len { return -1 }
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
      def rs = x509_der_tlv(b,key_off,key_off+key_len)
      if !rs["ok"] || rs["tag"] != 48 || rs["next"] != key_off + key_len { return {"ok":false} }
      def n = _x_tlv(b, rs["off"], rs["next"], 2)
      if !n["ok"] { return {"ok":false} }
      def e = _x_tlv(b, n["next"], rs["next"], 2)
      if !e["ok"] || e["next"] != rs["next"] || n["len"] == 0 || e["len"] == 0 { return {"ok":false} }
      return {"ok":true,"alg":"rsa","n":_x_copy(b,n["off"],n["len"]),"e":_x_copy(b,e["off"],e["len"])}
   }
   if _x_oid(b, oid, "2a8648ce3d0201") {
      def curve = x509_der_tlv(b, oid["next"], alg["next"])
      if _x_oid(b, curve, "2a8648ce3d030107") { return {"ok":true,"alg":"p256","point":_x_copy(b,key_off,key_len)} }
      if _x_oid(b, curve, "2b81040022") { return {"ok":true,"alg":"p384","point":_x_copy(b,key_off,key_len)} }
      return {"ok":false}
   }
   if _x_oid(b, oid, "2b6570") && alg["next"] == oid["next"] && key_len == 32 {
      return {"ok":true,"alg":"ed25519","point":_x_copy(b,key_off,key_len)}
   }
   {"ok":false}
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
   if (hash_name=="sha256" && salt_len!=32) || (hash_name=="sha384" && salt_len!=48) { return "" }
   hash_name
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
      def known = _x_oid(b,oid,"551d13") || _x_oid(b,oid,"551d0f") || _x_oid(b,oid,"551d11") || _x_oid(b,oid,"551d0e")
      || _x_oid(b,oid,"551d25")
      if critical && !known { return {"ok":false} }
      if _x_oid(b,oid,"551d13") {
         def bc = _x_tlv(b,value["off"],value["next"],48)
         if !bc["ok"] { return {"ok":false} }
         mut r = bc["off"]
         if r < bc["next"] {
            def ca = x509_der_tlv(b,r,bc["next"])
            if ca["ok"] && ca["tag"] == 1 && ca["len"] == 1 {
               cert["is_ca"] = _xbyte(b,ca["off"]) == 255
               r=ca["next"]
            }
         }
         if r < bc["next"] {
            def pl = _x_tlv(b,r,bc["next"],2)
            if pl["ok"] && pl["next"] == bc["next"] && pl["len"] <= 2 {
               mut n=0
               mut k=0
               while k < pl["len"] {
                  n=n*256+_xbyte(b,pl["off"]+k)
                  k+=1
               }
               cert["path_len"]=n
            }
         }
         cert["has_basic_constraints"]=true
      }
      if _x_oid(b,oid,"551d0f") {
         def ku = _x_tlv(b,value["off"],value["next"],3)
         if !ku["ok"] || ku["len"] < 2 { return {"ok":false} }
         cert["has_key_usage"]=true
         cert["digital_signature"]=((_xbyte(b,ku["off"]+1) >> 7) & 1) == 1
         cert["key_cert_sign"]=((_xbyte(b,ku["off"]+1) >> 2) & 1) == 1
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
         if !names["ok"] { return {"ok":false} }
         mut r=names["off"]
         mut dns=[]
         mut ips=[]
         mut count=0
         while r < names["next"] {
            def gn=x509_der_tlv(b,r,names["next"])
            if !gn["ok"] { return {"ok":false} }
            if count < X509_MAX_SAN && gn["tag"] == 130 {
               dns=dns.append(_x_copy(b,gn["off"],gn["len"]))
               count+=1
            }
            if count < X509_MAX_SAN && gn["tag"] == 135 {
               ips=ips.append(_x_copy(b,gn["off"],gn["len"]))
               count+=1
            }
            r=gn["next"]
         }
         cert["san_present"]=true
         cert["san_dns"]=dns
         cert["san_ip"]=ips
      }
      p=ext["next"]
   }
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
   if !serial["ok"] || serial["len"] == 0 || (_xbyte(der,serial["off"]) & 128) != 0 { return {"ok":false,"error":NET_EBADRESP} }
   if serial["len"] > 1 && _xbyte(der,serial["off"]) == 0 && (_xbyte(der,serial["off"]+1) & 128) == 0 { return {"ok":false,"error":NET_EBADRESP} }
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
   mut sig_alg = "unknown"
   if _x_oid(der,aoid,"2a864886f70d01010b") { sig_alg="rsa-sha256" }
   elif _x_oid(der,aoid,"2a864886f70d01010c") { sig_alg="rsa-sha384" }
   elif _x_oid(der,aoid,"2a8648ce3d040302") { sig_alg="ecdsa-sha256" }
   elif _x_oid(der,aoid,"2a8648ce3d040303") { sig_alg="ecdsa-sha384" }
   elif _x_oid(der,aoid,"2b6570") { sig_alg="ed25519" }
   elif _x_oid(der,aoid,"2a864886f70d01010a") {
      def pss_hash=_x_pss_hash(der,salg)
      if pss_hash=="sha256" { sig_alg="rsa-pss-sha256" }
      if pss_hash=="sha384" { sig_alg="rsa-pss-sha384" }
      if pss_hash=="" { return {"ok":false,"error":NET_EPROTO} }
   }
   def outeralg = _x_tlv(der,tbs["next"],outer["next"],48)
   def bit = _x_tlv(der,outeralg["next"],outer["next"],3)
   if !outeralg["ok"] || !bit["ok"] || bit["next"] != outer["next"] || bit["len"] < 1 || _xbyte(der,bit["off"]) != 0 { return {"ok":false,"error":NET_EBADRESP} }
   if !_x_eq(der,salg["start"],salg["next"]-salg["start"],der,outeralg["start"],outeralg["next"]-outeralg["start"]) { return {"ok":false,"error":NET_EBADRESP} }
   mut cert = {"ok":true,"der":der,"tbs":_x_copy(der,outer["off"],tbs["next"]-outer["off"]),
      "issuer":_x_copy(der,issuer["start"],issuer["next"]-issuer["start"]),
      "subject":_x_copy(der,subject["start"],subject["next"]-subject["start"]),
      "sig_alg":sig_alg,"sig":_x_copy(der,bit["off"]+1,bit["len"]-1),"pubkey_alg":pk["alg"],
      "pubkey":pk,"not_before":valid["not_before"],"not_after":valid["not_after"],
      "is_ca":false,"path_len":-1,"has_key_usage":false,"key_cert_sign":false,
      "digital_signature":false,"extended_key_usage_present":false,"server_auth":false,
      "any_extended_key_usage":false,
      "san_present":false,"san_dns":[],"san_ip":[]}
   if ext_wrapper["ok"] { cert = _x_extensions(der,ext_wrapper,cert) }
   if !cert["ok"] { return {"ok":false,"error":NET_EBADRESP} }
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

fn _x_verify_sig(dict issuer, dict child) bool {
   def pk = issuer["pubkey"]
   def sig = child["sig"]
   def msg = child["tbs"]
   if child["sig_alg"] == "ed25519" && pk["alg"] == "ed25519" { return ed25519_verify(pk["point"],msg,sig) }
   if child["sig_alg"] == "ecdsa-sha256" && (pk["alg"] == "p256" || pk["alg"] == "p384") { return ecdsa_verify_sec1(sha256_bytes(msg),sig,pk["point"],pk["alg"]) }
   if child["sig_alg"] == "ecdsa-sha384" && (pk["alg"] == "p256" || pk["alg"] == "p384") { return ecdsa_verify_sec1(sha384_bytes(msg),sig,pk["point"],pk["alg"]) }
   if child["sig_alg"] == "rsa-sha256" && pk["alg"] == "rsa" { return rsa_pkcs1_v15_verify(msg,bytes_to_long(sig),bytes_to_long(pk["e"]),bytes_to_long(pk["n"]),"sha256") }
   if child["sig_alg"] == "rsa-sha384" && pk["alg"] == "rsa" { return rsa_pkcs1_v15_verify(msg,bytes_to_long(sig),bytes_to_long(pk["e"]),bytes_to_long(pk["n"]),"sha384") }
   if child["sig_alg"] == "rsa-pss-sha256" && pk["alg"] == "rsa" {
      return rsa_pss_verify(msg,bytes_to_long(sig),bytes_to_long(pk["e"]),bytes_to_long(pk["n"]),"sha256",32)
   }
   if child["sig_alg"] == "rsa-pss-sha384" && pk["alg"] == "rsa" { return rsa_pss_verify(msg,bytes_to_long(sig),bytes_to_long(pk["e"]),bytes_to_long(pk["n"]),"sha384",48) }
   false
}

fn _x_same_public_key(dict a, dict b) bool {
   if a["alg"] != b["alg"] { return false }
   if a["alg"] == "rsa" {
      ;; SPKI parsing preserves RSA integers as DER byte lists; bigint_eq
      ;; accepts bigint operands, and treats unrelated list pointers as zero.
      return net_bytes_eq(a["n"],b["n"]) && net_bytes_eq(a["e"],b["e"])
   }
   net_bytes_eq(a["point"],b["point"])
}

;; Roots indexed under this certificate's subject and issuer, without
;; duplicates (a self-issued root appears under both keys).
fn _x_root_candidates(dict index, dict c) list {
   def by_subject = index.get(c["subject"].hex, [])
   if net_bytes_eq(c["subject"], c["issuer"]) { return by_subject }
   mut out = by_subject
   def by_issuer = index.get(c["issuer"].hex, [])
   mut i = 0
   while i < by_issuer.len {
      out = out.append(by_issuer.get(i))
      i += 1
   }
   out
}

fn x509_verify_chain_with_roots(list chain, list roots, str host, int now=0, str purpose="any") dict {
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
   while i < chain.len {
      def c = chain.get(i)
      if !c["ok"] || now < c["not_before"] || now > c["not_after"] { return {"ok":false,"error":NET_EPROTO} }
      if i == 0 && !x509_match_host(c,host) { return {"ok":false,"error":NET_EPROTO} }
      if purpose=="tls_server" &&
      ((i == 0 && bool(c.get("has_key_usage",false)) && !bool(c.get("digital_signature",false))) ||
         (bool(c.get("extended_key_usage_present",false)) &&
            !bool(c.get("server_auth",false)) && !bool(c.get("any_extended_key_usage",false)))) {
         return {"ok":false,"error":NET_EPROTO}
      }
      if i + 1 < chain.len {
         def parent = chain.get(i+1)
         if !net_bytes_eq(c["issuer"],parent["subject"]) { return {"ok":false,"error":NET_EPROTO} }
         if !parent["is_ca"] || (parent["has_key_usage"] && !parent["key_cert_sign"]) || !_x_verify_sig(parent,c) { return {"ok":false,"error":NET_EPROTO} }
         if parent["path_len"] >= 0 && i > parent["path_len"] { return {"ok":false,"error":NET_EPROTO} }
      } else {
         ;; Only roots whose subject is this certificate's subject (an exact
         ;; or cross-signed anchor) or its issuer can establish trust.
         def candidates=_x_root_candidates(index,c)
         mut r=0
         mut trusted=false
         while !trusted && r<candidates.len {
            def root=candidates.get(r)
            if net_bytes_eq(c["der"],root["der"]) && root["is_ca"] &&
            (!root.get("has_key_usage",false) || root.get("key_cert_sign",false)) &&
            now>=root["not_before"] && now<=root["not_after"] { trusted=true }
            ;; A cross-signed CA may stand in for a trusted root when the
            ;; system store holds the same subject and public key. Never let
            ;; the peer leaf itself take this shortcut: its subject and SPKI
            ;; are public data, so a self-signed copy would otherwise become
            ;; a trust anchor for any host. Only a CA below the leaf may use
            ;; it.
            if !trusted && i > 0 && c["is_ca"] && net_bytes_eq(c["subject"],root["subject"]) && root["is_ca"] &&
            (!root.get("has_key_usage",false) || root.get("key_cert_sign",false)) &&
            now>=root["not_before"] && now<=root["not_after"] &&
            (root["path_len"]<0 || chain.len-2<=root["path_len"]) &&
            _x_same_public_key(c["pubkey"],root["pubkey"]) { trusted=true }
            if !trusted && net_bytes_eq(c["issuer"],root["subject"]) && root["is_ca"] && (!root["has_key_usage"] || root["key_cert_sign"]) &&
            now>=root["not_before"] && now<=root["not_after"] &&
            (root["path_len"]<0 || chain.len-2<=root["path_len"]) && _x_verify_sig(root,c) { trusted=true }
            r+=1
         }
         if !trusted { return {"ok":false,"error":NET_ENOTFOUND} }
      }
      i += 1
   }
   {"ok":true,"error":NET_OK}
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
      def key = root["subject"].hex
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
