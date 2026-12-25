;; Strict native DER/PEM parsing for X.509 Certificate Revocation Lists.
;; Parsing does not establish trust or verify the CRL signature; callers must
;; pass the returned TBS and signature to an issuer-key verification path.
module core.os.net.x509_crl(x509_crl_parse_der, x509_crl_parse_pem, x509_verify_chain_with_crls)
use core
use core.os.net.x509 (x509_der_tlv, x509_parse_time, x509_verify_chain_with_roots,
   x509_load_system_roots, x509_crl_signature_valid)
use core.os.net.bytes (net_bytes_eq, bytes_to_hex)
use core.math.bin (base64_to_bytes)
use core.str (split, strip, startswith, str_slice)

def X509_CRL_MAX_DER=1048576
def X509_CRL_MAX_ENTRIES=100000

fn _crl_byte(any data,int pos) int {
   if pos<0||pos>=data.len { return -1 }
   if is_bytes(data) { return load8(data,pos)&255 }
   int(data[pos])&255
}

fn _crl_tlv(any data,int pos,int end,int wanted=-1) dict {
   def t=x509_der_tlv(data,pos,end)
   if !t.get("ok",false) || (wanted>=0 && int(t.get("tag",-2))!=wanted) { return {"ok":false} }
   t
}

fn _crl_copy(any data,int pos,int count) list<int> {
   if pos<0||count<0||pos+count>data.len { return [] }
   mut out=list(count)
   __list_set_len(out,count)
   mut i=0
   while i<count { out[i]=_crl_byte(data,pos+i) i+=1 }
   out
}

fn _crl_equal(any left,any right) bool {
   if left.len!=right.len { return false }
   mut i=0
   while i<left.len { if _crl_byte(left,i)!=_crl_byte(right,i) { return false } i+=1 }
   true
}

fn _crl_oid_canonical(any data,dict tlv) bool {
   if !tlv.get("ok",false)||int(tlv.get("tag",0))!=6||int(tlv.get("len",0))==0 { return false }
   mut at_start=true
   mut i=0
   while i<int(tlv["len"]) {
      def c=_crl_byte(data,int(tlv["off"])+i)
      if at_start&&c==128 { return false }
      at_start=(c&128)==0
      i+=1
   }
   at_start
}

fn _crl_oid_is(any data,dict tlv,str expected) bool {
   if !_crl_oid_canonical(data,tlv)||int(tlv["len"])*2!=expected.len { return false }
   def digits="0123456789abcdef"
   mut i=0
   while i<int(tlv["len"]) {
      def c=_crl_byte(data,int(tlv["off"])+i)
      if str_slice(expected,2*i,2*i+2)!=str_slice(digits,c>>4,(c>>4)+1)+str_slice(digits,c&15,(c&15)+1) { return false }
      i+=1
   }
   true
}

fn _crl_der_valid(any data,int pos,int end,int depth) bool {
   if depth>16 { return false }
   def t=_crl_tlv(data,pos,end)
   if !t.get("ok",false) { return false }
   def tag=int(t["tag"])
   def cls=(tag>>6)&3
   def num=tag&31
   def constructed=(tag&32)!=0
   if cls==0 {
      if (num==16||num==17)&&!constructed { return false }
      if constructed&&num!=16&&num!=17 { return false }
      if num==1&&(int(t["len"])!=1||(_crl_byte(data,int(t["off"]))!=0&&_crl_byte(data,int(t["off"]))!=255)) { return false }
      if num==2||num==10 {
         if int(t["len"])==0 { return false }
         if int(t["len"])>1 {
            def first=_crl_byte(data,int(t["off"]))
            def second=_crl_byte(data,int(t["off"])+1)
            if first==0&&(second&128)==0 { return false }
            if first==255&&(second&128)!=0 { return false }
         }
      }
      if num==5&&int(t["len"])!=0 { return false }
      if num==6&&!_crl_oid_canonical(data,t) { return false }
      if (num==23||num==24) && x509_parse_time(_crl_copy(data,int(t["start"]),int(t["next"])-int(t["start"])))<0 { return false }
   }
   if constructed {
      mut p=int(t["off"])
      while p<int(t["next"]) {
         def child=_crl_tlv(data,p,int(t["next"]))
         if !child.get("ok",false)||!_crl_der_valid(data,p,int(t["next"]),depth+1) { return false }
         p=int(child["next"])
      }
      if p!=int(t["next"]) { return false }
   }
   true
}

fn _crl_signature_algorithm(any data,dict alg) str {
   def oid=_crl_tlv(data,int(alg["off"]),int(alg["next"]),6)
   if !oid.get("ok",false) { return "" }
   def rest=int(oid["next"])
   mut params_ok=rest==int(alg["next"])
   if !params_ok {
      def nullp=_crl_tlv(data,rest,int(alg["next"]),5)
      params_ok=nullp.get("ok",false)&&int(nullp.get("len",-1))==0&&int(nullp.get("next",-1))==int(alg["next"])
   }
   if _crl_oid_is(data,oid,"2a8648ce3d040302") { return rest==int(alg["next"])?"ecdsa-sha256":"" }
   if _crl_oid_is(data,oid,"2a8648ce3d040303") { return rest==int(alg["next"])?"ecdsa-sha384":"" }
   if _crl_oid_is(data,oid,"2a8648ce3d040304") { return rest==int(alg["next"])?"ecdsa-sha512":"" }
   if _crl_oid_is(data,oid,"2b6570") { return rest==int(alg["next"])?"ed25519":"" }
   if _crl_oid_is(data,oid,"2a864886f70d01010b") { return params_ok?"rsa-sha256":"" }
   if _crl_oid_is(data,oid,"2a864886f70d01010c") { return params_ok?"rsa-sha384":"" }
   if _crl_oid_is(data,oid,"2a864886f70d01010d") { return params_ok?"rsa-sha512":"" }
   ""
}

fn _crl_serial(any data,dict integer) list<int> {
   if !integer.get("ok",false)||int(integer.get("tag",0))!=2||int(integer.get("len",0))==0||int(integer.get("len",0))>20 { return [] }
   if (_crl_byte(data,int(integer["off"]))&128)!=0 { return [] }
   if int(integer["len"])>1&&_crl_byte(data,int(integer["off"]))==0&&(_crl_byte(data,int(integer["off"])+1)&128)==0 { return [] }
   mut nonzero=false
   mut i=0
   while i<int(integer["len"]) { if _crl_byte(data,int(integer["off"])+i)!=0 { nonzero=true } i+=1 }
   if !nonzero { return [] }
   mut start=int(integer["off"])
   mut count=int(integer["len"])
   if count>1&&_crl_byte(data,start)==0 { start+=1 count-=1 }
   _crl_copy(data,start,count)
}

fn _crl_number(any data,dict integer) list<int> {
   if !integer.get("ok",false)||int(integer.get("tag",0))!=2||int(integer.get("len",0))==0||
   int(integer.get("len",0))>21||(_crl_byte(data,int(integer["off"]))&128)!=0 { return [] }
   mut start=int(integer["off"])
   mut count=int(integer["len"])
   if count>1&&_crl_byte(data,start)==0 { start+=1 count-=1 }
   if count>20 { return [] }
   _crl_copy(data,start,count)
}

fn _crl_number_compare(any left,any right) int {
   mut li=0
   mut ri=0
   while li<left.len-1&&int(left.get(li,0))==0 { li+=1 }
   while ri<right.len-1&&int(right.get(ri,0))==0 { ri+=1 }
   def ll=left.len-li
   def rl=right.len-ri
   if ll<rl { return -1 }
   if ll>rl { return 1 }
   mut i=0
   while i<ll {
      def a=int(left[li+i])&255
      def b=int(right[ri+i])&255
      if a<b { return -1 }
      if a>b { return 1 }
      i+=1
   }
   0
}

;; Parse the critical CRL IssuingDistributionPoint extension. The verifier
;; supports direct reason-limited partitions and fails closed on indirect CRLs.
fn _crl_idp_parse(any data,dict value) dict {
   def seq=_crl_tlv(data,int(value["off"]),int(value["next"]),48)
   if !seq.get("ok",false)||int(seq["next"])!=int(value["next"]) { return {"ok":false} }
   mut p=int(seq["off"])
   mut previous=-1
   mut distribution_point=[]
   mut distribution_point_kind=""
   mut distribution_point_names=[]
   mut reasons=[]
   mut only_user=false
   mut only_ca=false
   mut indirect=false
   mut only_attribute=false
   mut seen_scope=false
   while p<int(seq["next"]) {
      def field=_crl_tlv(data,p,int(seq["next"]))
      if !field.get("ok",false) { return {"ok":false} }
      def tag=int(field["tag"])
      mut rank=-1
      if tag==160 { rank=0 }
      elif tag==129 { rank=1 }
      elif tag==130 { rank=2 }
      elif tag==131 { rank=3 }
      elif tag==132 { rank=4 }
      elif tag==133 { rank=5 }
      else { return {"ok":false} }
      if rank<=previous { return {"ok":false} }
      previous=rank
      if tag==160 {
         def choice=_crl_tlv(data,int(field["off"]),int(field["next"]))
         if !choice.get("ok",false)||int(choice["next"])!=int(field["next"])||
         (int(choice["tag"])!=160&&int(choice["tag"])!=161)||int(choice["len"])==0 {
            return {"ok":false}
         }
         if int(choice["tag"])==160 {
            distribution_point_kind="full_name"
            mut np=int(choice["off"])
            while np<int(choice["next"]) {
               def gn=_crl_tlv(data,np,int(choice["next"]))
               if !gn.get("ok",false) { return {"ok":false} }
               def gtag=int(gn["tag"])
               if gtag!=160&&gtag!=129&&gtag!=130&&gtag!=163&&gtag!=164&&gtag!=165&&gtag!=134&&gtag!=135&&gtag!=136 {
                  return {"ok":false}
               }
               if gtag==135&&int(gn["len"])!=4&&int(gn["len"])!=16 { return {"ok":false} }
               distribution_point_names=distribution_point_names.append({"tag":gtag,
                     "value":_crl_copy(data,int(gn["off"]),int(gn["len"]))})
               if distribution_point_names.len>32 { return {"ok":false} }
               np=int(gn["next"])
            }
            if distribution_point_names.len==0 { return {"ok":false} }
         } else { distribution_point_kind="relative_name" }
         distribution_point=_crl_copy(data,int(field["start"]),int(field["next"])-int(field["start"]))
         seen_scope=true
      } elif tag==131 {
         if int(field["len"])<2||int(field["len"])>3 { return {"ok":false} }
         def unused=_crl_byte(data,int(field["off"]))
         if unused<0||unused>7 { return {"ok":false} }
         def last=_crl_byte(data,int(field["next"])-1)
         if unused>0&&(last&((1<<unused)-1))!=0 { return {"ok":false} }
         reasons=_crl_copy(data,int(field["off"]),int(field["len"]))
         if reasons.len<2||_crl_reason_mask(reasons,true).len!=2 { return {"ok":false} }
         seen_scope=true
      } else {
         if int(field["len"])!=1||_crl_byte(data,int(field["off"]))!=255 { return {"ok":false} }
         if tag==129 { only_user=true }
         elif tag==130 { only_ca=true }
         elif tag==132 { indirect=true }
         else { only_attribute=true }
         seen_scope=true
      }
      p=int(field["next"])
   }
   if !seen_scope||(only_user&&only_ca)||(only_attribute&&(only_user||only_ca)) { return {"ok":false} }
   {"ok":true,"distribution_point":distribution_point,"distribution_point_kind":distribution_point_kind,
      "distribution_point_names":distribution_point_names,"reasons":reasons,
      "only_user_certs":only_user,"only_ca_certs":only_ca,"indirect_crl":indirect,
      "only_attribute_certs":only_attribute}
}

fn _crl_extensions(any data,dict sequence,bool entry) dict {
   if !sequence.get("ok",false)||int(sequence.get("tag",0))!=48 { return {"ok":false} }
   mut p=int(sequence["off"])
   mut seen=[]
   mut number=[]
   mut aki_key=[]
   mut delta_base_number=[]
   mut issuing_distribution_point={}
   mut reason_code=-1
   mut invalidity_date=-1
   mut count=0
   while p<int(sequence["next"]) {
      def ext=_crl_tlv(data,p,int(sequence["next"]),48)
      if !ext.get("ok",false) { return {"ok":false} }
      def oid=_crl_tlv(data,int(ext["off"]),int(ext["next"]),6)
      if !oid.get("ok",false)||!_crl_oid_canonical(data,oid) { return {"ok":false} }
      def oid_bytes=_crl_copy(data,int(oid["off"]),int(oid["len"]))
      mut si=0
      while si<seen.len { if _crl_equal(seen.get(si,[]),oid_bytes) { return {"ok":false} } si+=1 }
      seen=seen.append(oid_bytes)
      mut q=int(oid["next"])
      def next=_crl_tlv(data,q,int(ext["next"]))
      mut critical=false
      if next.get("ok",false)&&int(next.get("tag",0))==1 {
         if int(next.get("len",0))!=1||_crl_byte(data,int(next["off"]))!=255 { return {"ok":false} }
         critical=true
         q=int(next["next"])
      }
      def value=_crl_tlv(data,q,int(ext["next"]),4)
      if !value.get("ok",false)||int(value["next"])!=int(ext["next"]) { return {"ok":false} }
      if entry {
         def reason=_crl_oid_is(data,oid,"551d15")
         def invalidity=_crl_oid_is(data,oid,"551d18")
         ;; certificateIssuer changes CRL scope and requires indirect-CRL
         ;; processing, which this verifier does not implement.
         if _crl_oid_is(data,oid,"551d1d") || (critical && !reason && !invalidity) { return {"ok":false} }
         if reason {
            if critical { return {"ok":false} }
            def code=_crl_tlv(data,int(value["off"]),int(value["next"]),10)
            if !code.get("ok",false)||int(code["next"])!=int(value["next"])||int(code["len"])!=1 { return {"ok":false} }
            reason_code=_crl_byte(data,int(code["off"]))
            ;; Reason code 7 is reserved. removeFromCRL is validated after
            ;; the CRL-level delta indicator has been parsed.
            if reason_code<0||reason_code>10||reason_code==7 { return {"ok":false} }
         }
         if invalidity {
            if critical { return {"ok":false} }
            def time=_crl_tlv(data,int(value["off"]),int(value["next"]),24)
            if !time.get("ok",false)||int(time["next"])!=int(value["next"]) { return {"ok":false} }
            invalidity_date=x509_parse_time(_crl_copy(data,int(time["start"]),int(time["next"])-int(time["start"])))
            if invalidity_date<0 { return {"ok":false} }
         }
         count+=1
         if count>128 { return {"ok":false} }
         p=int(ext["next"])
         continue
      }
      def crl_number=_crl_oid_is(data,oid,"551d14")
      def authority_key_id=_crl_oid_is(data,oid,"551d23")
      def delta_indicator=_crl_oid_is(data,oid,"551d1b")
      def issuing_point=_crl_oid_is(data,oid,"551d1c")
      if critical && !crl_number && !authority_key_id && !delta_indicator && !issuing_point { return {"ok":false} }
      if issuing_point {
         if !critical { return {"ok":false} }
         issuing_distribution_point=_crl_idp_parse(data,value)
         if !issuing_distribution_point.get("ok",false) { return {"ok":false} }
      }
      if crl_number {
         if critical { return {"ok":false} }
         def n=_crl_tlv(data,int(value["off"]),int(value["next"]),2)
         if !n.get("ok",false)||int(n["next"])!=int(value["next"]) { return {"ok":false} }
         number=_crl_number(data,n)
         if number.len==0 { return {"ok":false} }
      }
      if authority_key_id {
         if critical||!_crl_der_valid(data,int(value["off"]),int(value["next"]),0) { return {"ok":false} }
         def aki=_crl_tlv(data,int(value["off"]),int(value["next"]),48)
         if !aki.get("ok",false)||int(aki["next"])!=int(value["next"])||int(aki["len"])==0 { return {"ok":false} }
         mut aq=int(aki["off"])
         mut previous_rank=-1
         mut fields=0
         while aq<int(aki["next"]) {
            def field=_crl_tlv(data,aq,int(aki["next"]))
            if !field.get("ok",false)||(int(field["tag"])!=128&&int(field["tag"])!=161&&int(field["tag"])!=130) { return {"ok":false} }
            def rank=int(field["tag"])==128?0:(int(field["tag"])==161?1:2)
            if rank<=previous_rank { return {"ok":false} }
            previous_rank=rank
            if int(field["tag"])==128 {
               if int(field["len"])==0 { return {"ok":false} }
               aki_key=_crl_copy(data,int(field["off"]),int(field["len"]))
            }
            if int(field["tag"])==161&&int(field["len"])==0 { return {"ok":false} }
            if int(field["tag"])==130&&(int(field["len"])==0||int(field["len"])>20||(_crl_byte(data,int(field["off"]))&128)!=0) { return {"ok":false} }
            fields+=1
            aq=int(field["next"])
         }
         if fields==0||aki_key.len==0 { return {"ok":false} }
      }
      if delta_indicator {
         if !critical { return {"ok":false} }
         def base=_crl_tlv(data,int(value["off"]),int(value["next"]),2)
         if !base.get("ok",false)||int(base["next"])!=int(value["next"]) { return {"ok":false} }
         delta_base_number=_crl_number(data,base)
         if delta_base_number.len==0 { return {"ok":false} }
      }
      count+=1
      if count>128 { return {"ok":false} }
      p=int(ext["next"])
   }
   {"ok":p==int(sequence["next"]),"number":number,"authority_key_id":aki_key,
      "delta_base_number":delta_base_number,
      "issuing_distribution_point":issuing_distribution_point,
      "reason_code":reason_code,"invalidity_date":invalidity_date,"count":count}
}

fn x509_crl_parse_der(any der) dict {
   if !(is_list(der)||is_bytes(der))||der.len<32||der.len>X509_CRL_MAX_DER { return {"ok":false,"error":"size"} }
   if !_crl_der_valid(der,0,der.len,0) { return {"ok":false,"error":"der"} }
   def outer=_crl_tlv(der,0,der.len,48)
   if !outer.get("ok",false)||int(outer["next"])!=der.len { return {"ok":false,"error":"outer"} }
   def tbs=_crl_tlv(der,int(outer["off"]),int(outer["next"]),48)
   if !tbs.get("ok",false) { return {"ok":false,"error":"tbs"} }
   mut p=int(tbs["off"])
   mut version=0
   def first=_crl_tlv(der,p,int(tbs["next"]))
   if first.get("ok",false)&&int(first.get("tag",0))==2 {
      if int(first["len"])!=1||_crl_byte(der,int(first["off"]))!=1 { return {"ok":false,"error":"version"} }
      version=1
      p=int(first["next"])
   }
   def inner_alg=_crl_tlv(der,p,int(tbs["next"]),48)
   if !inner_alg.get("ok",false) { return {"ok":false,"error":"algorithm"} }
   def sig_alg=_crl_signature_algorithm(der,inner_alg)
   if sig_alg=="" { return {"ok":false,"error":"algorithm"} }
   p=int(inner_alg["next"])
   def issuer=_crl_tlv(der,p,int(tbs["next"]),48)
   if !issuer.get("ok",false)||int(issuer["len"])==0 { return {"ok":false,"error":"issuer"} }
   p=int(issuer["next"])
   def this_tlv=_crl_tlv(der,p,int(tbs["next"]))
   if !this_tlv.get("ok",false)||(int(this_tlv["tag"])!=23&&int(this_tlv["tag"])!=24) { return {"ok":false,"error":"thisUpdate"} }
   def this_update=x509_parse_time(_crl_copy(der,int(this_tlv["start"]),int(this_tlv["next"])-int(this_tlv["start"])))
   if this_update<0 { return {"ok":false,"error":"thisUpdate"} }
   p=int(this_tlv["next"])
   mut next_update=-1
   def maybe_next=_crl_tlv(der,p,int(tbs["next"]))
   if maybe_next.get("ok",false)&&(int(maybe_next["tag"])==23||int(maybe_next["tag"])==24) {
      next_update=x509_parse_time(_crl_copy(der,int(maybe_next["start"]),int(maybe_next["next"])-int(maybe_next["start"])))
      if next_update<this_update { return {"ok":false,"error":"nextUpdate"} }
      p=int(maybe_next["next"])
   }
   mut revoked=[]
   mut seen_serials=dict(0)
   mut saw_entries=false
   def maybe_entries=_crl_tlv(der,p,int(tbs["next"]))
   if maybe_entries.get("ok",false)&&int(maybe_entries.get("tag",0))==48 {
      saw_entries=true
      if int(maybe_entries["len"])>0 {
         mut q=int(maybe_entries["off"])
         while q<int(maybe_entries["next"]) {
            if revoked.len>=X509_CRL_MAX_ENTRIES { return {"ok":false,"error":"entry-limit"} }
            def entry=_crl_tlv(der,q,int(maybe_entries["next"]),48)
            if !entry.get("ok",false) { return {"ok":false,"error":"entry"} }
            def serial_tlv=_crl_tlv(der,int(entry["off"]),int(entry["next"]),2)
            def date_tlv=_crl_tlv(der,int(serial_tlv.get("next",0)),int(entry["next"]))
            if !serial_tlv.get("ok",false)||!date_tlv.get("ok",false)||(int(date_tlv["tag"])!=23&&int(date_tlv["tag"])!=24) { return {"ok":false,"error":"entry"} }
            def serial=_crl_serial(der,serial_tlv)
            def date=x509_parse_time(_crl_copy(der,int(date_tlv["start"]),int(date_tlv["next"])-int(date_tlv["start"])))
            if serial.len==0||date<0 { return {"ok":false,"error":"entry"} }
            mut rnext=int(date_tlv["next"])
            mut reason_code=-1
            mut invalidity_date=-1
            if rnext<int(entry["next"]) {
               def ex=_crl_tlv(der,rnext,int(entry["next"]),48)
               if !ex.get("ok",false)||int(ex["next"])!=int(entry["next"]) { return {"ok":false,"error":"entry-extensions"} }
               def extensions=_crl_extensions(der,ex,true)
               if !extensions.get("ok",false) { return {"ok":false,"error":"entry-extensions"} }
               reason_code=int(extensions.get("reason_code",-1))
               invalidity_date=int(extensions.get("invalidity_date",-1))
            } elif rnext!=int(entry["next"]) { return {"ok":false,"error":"entry"} }
            def serial_key=bytes_to_hex(serial)
            if seen_serials.has(serial_key) { return {"ok":false,"error":"duplicate-serial"} }
            seen_serials[serial_key]=true
            revoked=revoked.append({"serial":serial,"date":date,
                  "reason_code":reason_code,"invalidity_date":invalidity_date})
            q=int(entry["next"])
         }
      }
      p=int(maybe_entries["next"])
   }
   mut crl_number=[]
   mut authority_key_id=[]
   mut delta_base_number=[]
   mut issuing_distribution_point={}
   if p<int(tbs["next"]) {
      def wrapper=_crl_tlv(der,p,int(tbs["next"]),160)
      if !wrapper.get("ok",false)||int(wrapper["next"])!=int(tbs["next"])||version!=1 { return {"ok":false,"error":"extensions"} }
      def extensions=_crl_tlv(der,int(wrapper["off"]),int(wrapper["next"]),48)
      if !extensions.get("ok",false)||int(extensions["next"])!=int(wrapper["next"]) { return {"ok":false,"error":"extensions"} }
      def parsed_extensions=_crl_extensions(der,extensions,false)
      if !parsed_extensions.get("ok",false) { return {"ok":false,"error":"extensions"} }
      crl_number=parsed_extensions.get("number",[])
      authority_key_id=parsed_extensions.get("authority_key_id",[])
      delta_base_number=parsed_extensions.get("delta_base_number",[])
      issuing_distribution_point=parsed_extensions.get("issuing_distribution_point",{})
      p=int(wrapper["next"])
   }
   if p!=int(tbs["next"]) { return {"ok":false,"error":"trailing"} }
   ;; RFC 5280 requires v2 CRLs to carry nextUpdate, cRLNumber, and AKI using
   ;; the keyIdentifier method. Do not treat an incomplete CRL as usable.
   if version!=1||next_update<0||crl_number.len==0||authority_key_id.len==0 {
      return {"ok":false,"error":"required-fields"}
   }
   if delta_base_number.len>0 && _crl_number_compare(crl_number,delta_base_number)<=0 {
      return {"ok":false,"error":"delta-number-order"}
   }
   mut revoked_index=0
   while revoked_index<revoked.len {
      if int(revoked[revoked_index].get("reason_code",-1))==8 && delta_base_number.len==0 {
         return {"ok":false,"error":"removeFromCRL-without-delta"}
      }
      revoked_index+=1
   }
   def outer_alg=_crl_tlv(der,int(tbs["next"]),int(outer["next"]),48)
   if !outer_alg.get("ok",false) { return {"ok":false,"error":"outer-algorithm"} }
   def outer_sig_alg=_crl_signature_algorithm(der,outer_alg)
   if outer_sig_alg==""||outer_sig_alg!=sig_alg { return {"ok":false,"error":"algorithm-mismatch"} }
   def bits=_crl_tlv(der,int(outer_alg["next"]),int(outer["next"]),3)
   if !bits.get("ok",false)||int(bits["next"])!=int(outer["next"])||int(bits["len"])<2||_crl_byte(der,int(bits["off"]))!=0 { return {"ok":false,"error":"signature"} }
   {"ok":true,"version":version,"is_delta":delta_base_number.len>0,"delta_base_number":delta_base_number,
      "issuing_distribution_point":issuing_distribution_point,
      "issuer":_crl_copy(der,int(issuer["start"]),int(issuer["next"])-int(issuer["start"])),
      "this_update":this_update,"next_update":next_update,"revoked":revoked,"has_entries":saw_entries,
      "crl_number":crl_number,"authority_key_id":authority_key_id,"signature_alg":sig_alg,"tbs":_crl_copy(der,int(tbs["start"]),int(tbs["next"])-int(tbs["start"])),
      "signature":_crl_copy(der,int(bits["off"])+1,int(bits["len"])-1),"der":der}
}

fn x509_crl_parse_pem(str pem) list<dict> {
   if pem.len>2097152 { return [] }
   mut out=[]
   mut active=false
   mut encoded=""
   def lines=split(pem,"\n")
   mut i=0
   while i<lines.len {
      def line=strip(to_str(lines.get(i)))
      if line=="-----BEGIN X509 CRL-----" { if active { return [] } active=true encoded="" }
      elif line=="-----END X509 CRL-----"&&active {
         def der=base64_to_bytes(encoded)
         def parsed=x509_crl_parse_der(der)
         if !parsed.get("ok",false) { return [] }
         out=out.append(parsed)
         active=false
         encoded=""
      } elif active {
         if startswith(line,"-----")||line.len>128 { return [] }
         encoded+=line
      }
      i+=1
   }
   if active { return [] }
   out
}

fn _crl_idp_same_scope(dict left,dict right) bool {
   def left_present=left.get("ok",false)
   def right_present=right.get("ok",false)
   if left_present!=right_present { return false }
   if !left_present { return true }
   net_bytes_eq(left.get("distribution_point",[]),right.get("distribution_point",[]))&&
   net_bytes_eq(left.get("reasons",[]),right.get("reasons",[]))&&
   bool(left.get("only_user_certs",false))==bool(right.get("only_user_certs",false))&&
   bool(left.get("only_ca_certs",false))==bool(right.get("only_ca_certs",false))&&
   bool(left.get("indirect_crl",false))==bool(right.get("indirect_crl",false))&&
   bool(left.get("only_attribute_certs",false))==bool(right.get("only_attribute_certs",false))
}

fn _crl_general_names_intersect(list left,list right) bool {
   mut i=0
   while i<left.len {
      def a=left.get(i,{})
      mut j=0
      while j<right.len {
         def b=right.get(j,{})
         if int(a.get("tag",-1))==int(b.get("tag",-2))&&
         net_bytes_eq(a.get("value",[]),b.get("value",[])) { return true }
         j+=1
      }
      i+=1
   }
   false
}

;; Decode the RFC 5280 ReasonFlags BIT STRING (MSB-first ASN.1 named bits)
;; into a compact mask: reasons 1..7 in the first byte, reason 8 in bit zero
;; of the second. Bit zero is reserved and never contributes coverage.
fn _crl_reason_mask(any bits,bool includes_unused) list {
   if bits.len==0 { return [127,1] }
   if !includes_unused||bits.len<2||bits.len>3 { return [] }
   def unused=int(bits.get(0,0))
   def first=int(bits.get(1,0))&255
   def second=int(bits.get(2,0))&255
   if unused<0||unused>7||(first&128)!=0||(second&127)!=0 { return [] }
   def last=bits.len==3?second:first
   if (last&((1<<unused)-1))!=0 { return [] }
   if bits.len==3&&(second!=128||unused!=7) { return [] }
   if bits.len==2 {
      if first==0 { return [] }
      mut expected_unused=0
      while expected_unused<8&&((first>>expected_unused)&1)==0 { expected_unused+=1 }
      if expected_unused!=unused { return [] }
   }
   mut reason_mask=0
   mut reason=1
   while reason<=7 {
      if (first&(1<<(7-reason)))!=0 { reason_mask=reason_mask|(1<<(reason-1)) }
      reason+=1
   }
   def reason8=bits.len==3?1:0
   if reason_mask==0&&reason8==0 { return [] }
   [reason_mask,reason8]
}

fn _crl_reason_union(list left,list right) list {
   [(int(left.get(0,0))|int(right.get(0,0)))&127,
      (int(left.get(1,0))|int(right.get(1,0)))&1]
}

fn _crl_reason_intersection(list left,list right) list {
   [int(left.get(0,0))&int(right.get(0,0))&127,
      int(left.get(1,0))&int(right.get(1,0))&1]
}

fn _crl_reason_overlaps(list left,list right) bool {
   (int(left.get(0,0))&int(right.get(0,0))&127)!=0||
   (int(left.get(1,0))&int(right.get(1,0))&1)!=0
}

fn _crl_reason_scope_covers_all(any bits,bool includes_unused) bool {
   def mask=_crl_reason_mask(bits,includes_unused)
   mask.len==2&&int(mask.get(0,0))==127&&int(mask.get(1,0))==1
}

fn _crl_required_reasons(dict cert) dict {
   def points=cert.get("crl_distribution_points",[])
   mut required=[0,0]
   if points.len==0 { return {"ok":true,"mask":[127,1]} }
   mut i=0
   while i<points.len {
      def dp=points.get(i,{})
      if dp.get("crl_issuer",[]).len>0 { return {"ok":false} }
      def mask=_crl_reason_mask(dp.get("reasons",[]),true)
      if mask.len!=2 { return {"ok":false} }
      required=_crl_reason_union(required,mask)
      i+=1
   }
   {"ok":true,"mask":required}
}

fn _crl_matches_certificate_scope(dict cert,dict crl) dict {
   def idp=crl.get("issuing_distribution_point",{})
   def has_idp=idp.get("ok",false)
   if has_idp&&(idp.get("indirect_crl",false)||idp.get("only_attribute_certs",false)) {
      return {"ok":false,"unsupported":true,"coverage":[0,0]}
   }
   def idp_reasons=_crl_reason_mask(has_idp?idp.get("reasons",[]):[],true)
   if idp_reasons.len!=2 { return {"ok":false,"unsupported":true,"coverage":[0,0]} }
   def points=cert.get("crl_distribution_points",[])
   if points.len==0 {
      if has_idp&&idp.get("distribution_point",[]).len>0 { return {"ok":false,"unsupported":false,"coverage":[0,0]} }
      if has_idp&&idp.get("only_user_certs",false)&&cert.get("is_ca",false) { return {"ok":false,"unsupported":false,"coverage":[0,0]} }
      if has_idp&&idp.get("only_ca_certs",false)&&!cert.get("is_ca",false) { return {"ok":false,"unsupported":false,"coverage":[0,0]} }
      return {"ok":true,"unsupported":false,"coverage":idp_reasons}
   }
   mut coverage=[0,0]
   mut matched=false
   mut i=0
   while i<points.len {
      def dp=points.get(i,{})
      if dp.get("crl_issuer",[]).len>0 { return {"ok":false,"unsupported":true,"coverage":[0,0]} }
      def dp_reasons=_crl_reason_mask(dp.get("reasons",[]),true)
      if dp_reasons.len!=2 { return {"ok":false,"unsupported":true,"coverage":[0,0]} }
      if has_idp&&idp.get("only_user_certs",false)&&cert.get("is_ca",false) { i+=1 continue }
      if has_idp&&idp.get("only_ca_certs",false)&&!cert.get("is_ca",false) { i+=1 continue }
      if has_idp&&idp.get("distribution_point",[]).len>0 {
         def cert_dp=dp.get("distribution_point",{})
         def idp_kind=to_str(idp.get("distribution_point_kind",""))
         def cert_kind=to_str(cert_dp.get("kind",""))
         mut name_match=false
         if idp_kind=="full_name"&&cert_kind=="full_name" {
            name_match=_crl_general_names_intersect(cert_dp.get("names",[]),idp.get("distribution_point_names",[]))
         } elif idp_kind=="relative_name"&&cert_kind=="relative_name" {
            name_match=net_bytes_eq(cert_dp.get("der",[]),idp.get("distribution_point",[]))
         }
         if !name_match { i+=1 continue }
      }
      matched=true
      coverage=_crl_reason_union(coverage,_crl_reason_intersection(dp_reasons,idp_reasons))
      i+=1
   }
   {"ok":matched,"unsupported":false,"coverage":coverage}
}

;; Validate a certificate path with caller-supplied, already parsed CRLs.
;; Every non-anchor certificate must have authenticated, fresh coverage of all
;; applicable revocation reasons from its selected issuer. Disjoint direct
;; reason partitions can be combined; overlapping/ambiguous candidates fail
;; closed. Delta CRLs are supported only with full-scope complete CRLs.
;; Indirect CRLs, cRLIssuer, FreshestCRL delta discovery, and fetching remain
;; unsupported and fail closed.
fn x509_verify_chain_with_crls(list chain, list roots, list crls, str host,
   int now=0, str purpose="any") dict {
   if crls.len>64 { return {"ok":false,"error":NET_EOVERFLOW,"stage":"crl-list-limit"} }
   def verified=x509_verify_chain_with_roots(chain,roots,host,now,purpose)
   if !verified.get("ok",false) { return verified }
   if now==0 { now=wallclock.unix() }
   def path=verified.get("verified_chain",chain)
   def anchor=verified.get("trust_anchor",{})
   mut i=0
   while i<path.len {
      def cert=path.get(i,{})
      if net_bytes_eq(cert.get("der",[]),anchor.get("der",[])) { i+=1 continue }
      mut issuer={}
      if i+1<path.len { issuer=path.get(i+1,{}) } else { issuer=anchor }
      if !issuer.get("ok",false)||!net_bytes_eq(cert.get("issuer",[]),issuer.get("subject",[])) {
         return {"ok":false,"error":NET_EPROTO,"stage":"crl-issuer"}
      }
      mut complete=[]
      mut complete_masks=[]
      mut deltas=[]
      mut j=0
      while j<crls.len {
         def crl=crls.get(j,{})
         if crl.get("ok",false) && net_bytes_eq(crl.get("issuer",[]),issuer.get("subject",[])) &&
         net_bytes_eq(crl.get("authority_key_id",[]),issuer.get("ski",[])) {
            def scope=_crl_matches_certificate_scope(cert,crl)
            if scope.get("unsupported",false) {
               return {"ok":false,"error":NET_EPROTO,"stage":"crl-scope-unsupported"}
            }
            if scope.get("ok",false) {
               def coverage=scope.get("coverage",[0,0])
               if bool(crl.get("is_delta",false)) {
                  if int(coverage.get(0,0))!=127||int(coverage.get(1,0))!=1 {
                     return {"ok":false,"error":NET_EPROTO,"stage":"crl-delta-reasons-unsupported"}
                  }
                  deltas=deltas.append(crl)
               } else {
                  complete=complete.append(crl)
                  complete_masks=complete_masks.append(coverage)
               }
            }
         }
         j+=1
      }
      def required=_crl_required_reasons(cert)
      if !required.get("ok",false)||int(required.get("mask",[]).get(0,0))!=127||
      int(required.get("mask",[]).get(1,0))!=1 {
         return {"ok":false,"error":NET_EPROTO,"stage":"crl-reason-coverage-incomplete"}
      }
      if complete.len>1 || (complete.len==1&&
         (int(complete_masks.get(0,[]).get(0,0))!=127||int(complete_masks.get(0,[]).get(1,0))!=1)) {
         if deltas.len>0 { return {"ok":false,"error":NET_EPROTO,"stage":"crl-delta-reasons-unsupported"} }
         mut coverage=[0,0]
         mut revoked_serials=[]
         mut ci=0
         while ci<complete.len {
            def candidate=complete.get(ci,{})
            def candidate_coverage=complete_masks.get(ci,[0,0])
            if _crl_reason_overlaps(coverage,candidate_coverage) {
               return {"ok":false,"error":NET_EPROTO,"stage":"crl-reason-overlap"}
            }
            if int(candidate.get("next_update",-1))<0||now<int(candidate.get("this_update",-1))||
            now>int(candidate.get("next_update",-1)) {
               return {"ok":false,"error":NET_EPROTO,"stage":"crl-time"}
            }
            if !x509_crl_signature_valid(issuer,candidate) {
               return {"ok":false,"error":NET_EPROTO,"stage":"crl-signature"}
            }
            coverage=_crl_reason_union(coverage,candidate_coverage)
            mut ri=0
            while ri<candidate.get("revoked",[]).len {
               def revoked_serial=candidate.get("revoked",[]).get(ri,{}).get("serial",[])
               mut seen=false
               mut si=0
               while si<revoked_serials.len {
                  if net_bytes_eq(revoked_serials.get(si,[]),revoked_serial) { seen=true }
                  si+=1
               }
               if !seen { revoked_serials=revoked_serials.append(revoked_serial) }
               ri+=1
            }
            ci+=1
         }
         if int(coverage.get(0,0))!=int(required.get("mask",[]).get(0,0))||
         int(coverage.get(1,0))!=int(required.get("mask",[]).get(1,0)) {
            return {"ok":false,"error":NET_EPROTO,"stage":"crl-missing-or-ambiguous"}
         }
         mut ri=0
         while ri<revoked_serials.len {
            if net_bytes_eq(cert.get("serial",[]),revoked_serials.get(ri,[])) {
               return {"ok":false,"error":NET_EPROTO,"stage":"certificate-revoked"}
            }
            ri+=1
         }
         i+=1
         continue
      }
      if complete.len!=1 { return {"ok":false,"error":NET_EPROTO,"stage":"crl-missing-or-ambiguous"} }
      def base=complete.get(0,{})
      if int(base.get("next_update",-1))<0 || now<int(base.get("this_update",-1)) || now>int(base.get("next_update",-1)) {
         return {"ok":false,"error":NET_EPROTO,"stage":"crl-time"}
      }
      if !x509_crl_signature_valid(issuer,base) { return {"ok":false,"error":NET_EPROTO,"stage":"crl-signature"} }
      mut delta={}
      mut di=0
      while di<deltas.len {
         def candidate=deltas.get(di,{})
         if !_crl_idp_same_scope(base.get("issuing_distribution_point",{}),
            candidate.get("issuing_distribution_point",{})) {
            return {"ok":false,"error":NET_EPROTO,"stage":"crl-delta-scope"}
         }
         if int(candidate.get("next_update",-1))<0 || now<int(candidate.get("this_update",-1)) || now>int(candidate.get("next_update",-1)) {
            return {"ok":false,"error":NET_EPROTO,"stage":"crl-delta-time"}
         }
         if !x509_crl_signature_valid(issuer,candidate) { return {"ok":false,"error":NET_EPROTO,"stage":"crl-delta-signature"} }
         mut choose=delta.get("ok",false)==false
         if delta.get("ok",false) {
            def candidate_time=int(candidate.get("this_update",-1))
            def selected_time=int(delta.get("this_update",-1))
            if candidate_time>selected_time { choose=true }
            elif candidate_time==selected_time {
               def order=_crl_number_compare(candidate.get("crl_number",[]),delta.get("crl_number",[]))
               if order>0 { choose=true }
               elif order==0 && !net_bytes_eq(candidate.get("der",[]),delta.get("der",[])) {
                  return {"ok":false,"error":NET_EPROTO,"stage":"crl-delta-ambiguous"}
               }
            }
         }
         if choose { delta=candidate }
         di+=1
      }
      if delta.get("ok",false) {
         if _crl_number_compare(base.get("crl_number",[]),delta.get("delta_base_number",[]))<0 ||
         _crl_number_compare(base.get("crl_number",[]),delta.get("crl_number",[]))>=0 {
            return {"ok":false,"error":NET_EPROTO,"stage":"crl-delta-base"}
         }
      }
      mut revoked_serials=[]
      mut r=0
      while r<base.get("revoked",[]).len {
         revoked_serials=revoked_serials.append(base.get("revoked",[]).get(r,{}).get("serial",[]))
         r+=1
      }
      if delta.get("ok",false) {
         r=0
         while r<delta.get("revoked",[]).len {
            def delta_entry=delta.get("revoked",[]).get(r,{})
            def delta_serial=delta_entry.get("serial",[])
            if int(delta_entry.get("reason_code",-1))==8 {
               mut retained=[]
               mut s=0
               while s<revoked_serials.len {
                  if !net_bytes_eq(revoked_serials.get(s,[]),delta_serial) { retained=retained.append(revoked_serials.get(s,[])) }
                  s+=1
               }
               revoked_serials=retained
            } else {
               mut found=false
               mut s=0
               while s<revoked_serials.len { if net_bytes_eq(revoked_serials.get(s,[]),delta_serial) { found=true } s+=1 }
               if !found { revoked_serials=revoked_serials.append(delta_serial) }
            }
            r+=1
         }
      }
      def serial=cert.get("serial",[])
      r=0
      while r<revoked_serials.len {
         if net_bytes_eq(serial,revoked_serials.get(r,[])) {
            return {"ok":false,"error":NET_EPROTO,"stage":"certificate-revoked"}
         }
         r+=1
      }
      i+=1
   }
   verified.set("revocation_checked",true)
}
