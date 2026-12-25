;; Native fixed-width NIST P-384 arithmetic and an RFC 6979/SHA-384 ECDSA
;; signer. Limbs are little-endian 16-bit words; field/scalar operations,
;; Jacobian point operations, and scalar multiplication use fixed-width
;; Montgomery arithmetic and pass the NY constant-time verifier. RFC 6979
;; nonce generation uses the fixed-buffer SHA-384/HMAC path, and the signer
;; matches the RFC 6979 A.2.6 public-key and signature vectors. P-384 signing
;; is integrated into TLS CertificateVerify. Fixed-size secret temporaries in
;; RFC 6979, ECDSA arithmetic, and SHA-384/HMAC are wiped through the runtime's
;; volatile secure-zero primitive. The wider signing path still needs a full
;; independent secret-lifetime audit.
module core.math.public_key.ecc.p384(
   p384_field_add, p384_field_sub, p384_field_mul,
   p384_scalar_add, p384_scalar_sub, p384_scalar_mul,
   p384_field_inverse, p384_scalar_inverse, p384_public_key_sec1, p384_ecdsa_sign_sha384)
use core.math.hash (sha384_bytes,_sha384_hmac_fixed)
use core.math.bin (str_to_bytes)

@verified
@constant_time
fn _p384_zeroize(list<int> buf) list<int> {
   rt_secure_zero_raw(buf,buf.len*8)
   buf
}

def P384_MASK=65535
def P384_ORDER_N0INV=56389

@verified
@constant_time
fn _p384_field_r2() list<int> {
   [1,0,65534,65535,0,0,2,0,0,0,65534,65535,0,0,2,0,1,0,0,0,0,0,0,0]
}

@verified
@constant_time
fn _p384_order_r2() list<int> {
   [2473,6580,39716,11569,42009,57114,33253,65341,10567,64696,18490,48190,
      7365,19115,18711,54285,26773,10278,23418,16304,48929,11065,60929,3204]
}

@verified
@constant_time
fn _p384_field_modulus() list<int> {
   [65535,65535,0,0,0,0,65535,65535,65534,65535,65535,65535,
      65535,65535,65535,65535,65535,65535,65535,65535,65535,65535,65535,65535]
}

@verified
@constant_time
fn _p384_order_modulus() list<int> {
   [10611,52421,6506,60652,42874,18608,3506,22554,11743,62519,19841,51043,
      65535,65535,65535,65535,65535,65535,65535,65535,65535,65535,65535,65535]
}

@verified
@constant_time
fn _p384_select(list<int> a,list<int> b,int bit) list<int> {
   def mask=0-(bit&1)
   mut list<int> out=[0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0]
   mut i=0
   while i<24 { out[i]=a[i]^((a[i]^b[i])&mask) i+=1 }
   out
}

fn _p384_from_bytes(any raw) list<int> {
   if !is_list(raw) || raw.len!=48 { return [] }
   mut list<int> out=[0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0]
   mut i=0
   while i<48 {
      def b=int(raw.get(i,0))
      if b<0 || b>255 { return [] }
      def limb=23-i/2
      if (i&1)==0 { out[limb]=b<<8 } else { out[limb]=out[limb]|b }
      i+=1
   }
   out
}

@verified
@constant_time
fn _p384_to_bytes(list<int> raw) list<int> {
   if raw.len!=24 { return [] }
   mut list<int> out=[0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0]
   mut i=0
   while i<24 {
      def limb=23-i
      out[2*i]=(raw[limb]>>8)&255
      out[2*i+1]=raw[limb]&255
      i+=1
   }
   out
}

@verified
@constant_time
fn _p384_lt(list<int> a,list<int> b) int {
   mut less=0
   mut greater=0
   mut i=23
   while i>=0 {
      def active=1-(less|greater)
      less=less|(active&((a[i]-b[i])>>63&1))
      greater=greater|(active&((b[i]-a[i])>>63&1))
      i-=1
   }
   less
}

@verified
@constant_time
fn _p384_add(list<int> a,list<int> b,list<int> m) list<int> {
   mut list<int> sum=[0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0]
   mut carry=0
   mut i=0
   while i<24 {
      def v=a[i]+b[i]+carry
      sum[i]=v&P384_MASK
      carry=v>>16
      i+=1
   }
   sum[24]=carry
   mut list<int> diff=[0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0]
   mut borrow=0
   i=0
   while i<25 {
      mut mv=0
      if i<24 { mv=int(m[i]) }
      def v=sum[i]-mv-borrow
      diff[i]=v&P384_MASK
      borrow=(v>>63)&1
      i+=1
   }
   def mask=0-(1-borrow)
   mut list<int> out=[0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0]
   i=0
   while i<24 { out[i]=sum[i]^((sum[i]^diff[i])&mask) i+=1 }
   out
}

@verified
@constant_time
fn _p384_sub(list<int> a,list<int> b,list<int> m) list<int> {
   mut list<int> diff=[0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0]
   mut borrow=0
   mut i=0
   while i<24 {
      def v=a[i]-b[i]-borrow
      diff[i]=v&P384_MASK
      borrow=(v>>63)&1
      i+=1
   }
   mut list<int> with_mod=[0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0]
   mut carry=0
   i=0
   while i<24 {
      def v=diff[i]+m[i]+carry
      with_mod[i]=v&P384_MASK
      carry=v>>16
      i+=1
   }
   def mask=0-borrow
   mut list<int> out=[0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0]
   i=0
   while i<24 { out[i]=diff[i]^((diff[i]^with_mod[i])&mask) i+=1 }
   out
}

fn _p384_op(any aa,any bb,bool scalar) list<list<int>> {
   if !is_list(aa) || !is_list(bb) || aa.len!=48 || bb.len!=48 { return [] }
   def m=scalar?_p384_order_modulus():_p384_field_modulus()
   def a=_p384_from_bytes(aa)
   def b=_p384_from_bytes(bb)
   if a.len!=24 || b.len!=24 || _p384_lt(a,m)!=1 || _p384_lt(b,m)!=1 { return [] }
   [a,b,m]
}

fn _p384_add_api(any a,any b,bool scalar) list<int> {
   def v=_p384_op(a,b,scalar)
   if v.len!=3 { return [] }
   _p384_to_bytes(_p384_add(v[0],v[1],v[2]))
}

fn _p384_sub_api(any a,any b,bool scalar) list<int> {
   def v=_p384_op(a,b,scalar)
   if v.len!=3 { return [] }
   _p384_to_bytes(_p384_sub(v[0],v[1],v[2]))
}

@verified
@constant_time
fn _p384_mul_mod(list<int> left,list<int> right,list<int> modulus) list<int> {
   mut list<int> acc=[0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0]
   mut addend=left
   mut bit_index=0
   while bit_index<384 {
      def bit=(right[bit_index/16]>>(bit_index&15))&1
      def sum=_p384_add(acc,addend,modulus)
      acc=_p384_select(acc,sum,bit)
      addend=_p384_add(addend,addend,modulus)
      bit_index+=1
   }
   acc
}

@verified
@constant_time
fn _p384_mont_mul_candidate(list<int> a,list<int> b,list<int> modulus,int n0inv) list<int> {
   mut list<int> t=[0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0]
   mut i=0
   while i<24 {
      mut carry=0
      mut j=0
      while j<24 {
         def k=i+j
         def v=t[k]+a[i]*b[j]+carry
         t[k]=v&P384_MASK
         carry=v>>16
         j+=1
      }
      mut k=i+24
      while k<50 { def v=t[k]+carry t[k]=v&P384_MASK carry=v>>16 k+=1 }
      i+=1
   }
   i=0
   while i<24 {
      def q=(t[i]*n0inv)&P384_MASK
      mut carry=0
      mut j=0
      while j<24 {
         def k=i+j
         def v=t[k]+q*modulus[j]+carry
         t[k]=v&P384_MASK
         carry=v>>16
         j+=1
      }
      mut k=i+24
      while k<50 { def v=t[k]+carry t[k]=v&P384_MASK carry=v>>16 k+=1 }
      i+=1
   }
   mut list<int> candidate=[0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0]
   i=0
   while i<25 { candidate[i]=t[i+24] i+=1 }
   mut list<int> diff=[0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0]
   mut borrow=0
   i=0
   while i<25 {
      mut mv=0
      if i<24 { mv=int(modulus[i]) }
      def v=candidate[i]-mv-borrow
      diff[i]=v&P384_MASK
      borrow=(v>>63)&1
      i+=1
   }
   def mask=0-(1-borrow)
   mut list<int> out=[0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0]
   i=0
   while i<24 { out[i]=candidate[i]^((candidate[i]^diff[i])&mask) i+=1 }
   out
}

@verified
@constant_time
fn _p384_mont_mod_candidate(list<int> left,list<int> right,list<int> modulus,list<int> r2,int n0inv) list<int> {
   def a=_p384_mont_mul_candidate(left,r2,modulus,n0inv)
   def b=_p384_mont_mul_candidate(right,r2,modulus,n0inv)
   def product=_p384_mont_mul_candidate(a,b,modulus,n0inv)
   def one=[1,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0]
   _p384_mont_mul_candidate(product,one,modulus,n0inv)
}

@verified
@constant_time
fn _p384_mul_mod_field(list<int> a,list<int> b,list<int> modulus) list<int> {
   _p384_mont_mod_candidate(a,b,modulus,_p384_field_r2(),1)
}

@verified
@constant_time
fn _p384_mul_mod_order(list<int> a,list<int> b,list<int> modulus) list<int> {
   _p384_mont_mod_candidate(a,b,modulus,_p384_order_r2(),P384_ORDER_N0INV)
}

fn _p384_mul_api(any aa,any bb,bool scalar) list<int> {
   def v=_p384_op(aa,bb,scalar)
   if v.len!=3 { return [] }
   _p384_to_bytes(scalar?_p384_mul_mod_order(v[0],v[1],v[2]):_p384_mul_mod_field(v[0],v[1],v[2]))
}

fn p384_field_add(any a,any b) list<int> { _p384_add_api(a,b,false) }

fn p384_field_sub(any a,any b) list<int> { _p384_sub_api(a,b,false) }

fn p384_field_mul(any a,any b) list<int> { _p384_mul_api(a,b,false) }

fn p384_scalar_add(any a,any b) list<int> { _p384_add_api(a,b,true) }

fn p384_scalar_sub(any a,any b) list<int> { _p384_sub_api(a,b,true) }

fn p384_scalar_mul(any a,any b) list<int> { _p384_mul_api(a,b,true) }

@verified
@constant_time
fn _p384_field_inverse_fixed(list<int> value) list<int> {
   def modulus=_p384_field_modulus()
   def exponent=[65533,65535,0,0,0,0,65535,65535,65534,65535,65535,65535,
      65535,65535,65535,65535,65535,65535,65535,65535,65535,65535,65535,65535]
   mut list<int> acc=[1,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0]
   mut bit_index=383
   while bit_index>=0 {
      acc=_p384_mul_mod_field(acc,acc,modulus)
      def bit=(exponent[bit_index/16]>>(bit_index&15))&1
      def product=_p384_mul_mod_field(acc,value,modulus)
      acc=_p384_select(acc,product,bit)
      bit_index-=1
   }
   acc
}

@verified
@constant_time
fn _p384_scalar_inverse_fixed(list<int> value) list<int> {
   def modulus=_p384_order_modulus()
   def exponent=[10609,52421,6506,60652,42874,18608,3506,22554,11743,62519,19841,51043,
      65535,65535,65535,65535,65535,65535,65535,65535,65535,65535,65535,65535]
   mut list<int> acc=[1,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0]
   mut bit_index=383
   while bit_index>=0 {
      acc=_p384_mul_mod_order(acc,acc,modulus)
      def bit=(exponent[bit_index/16]>>(bit_index&15))&1
      def product=_p384_mul_mod_order(acc,value,modulus)
      acc=_p384_select(acc,product,bit)
      bit_index-=1
   }
   acc
}

@verified
@constant_time
fn _p384_fadd(list<int> a,list<int> b) list<int> { _p384_add(a,b,_p384_field_modulus()) }

@verified
@constant_time
fn _p384_fsub(list<int> a,list<int> b) list<int> { _p384_sub(a,b,_p384_field_modulus()) }

@verified
@constant_time
fn _p384_fmul(list<int> a,list<int> b) list<int> { _p384_mul_mod_field(a,b,_p384_field_modulus()) }

@verified
@constant_time
fn _p384_fdouble(list<int> a) list<int> { _p384_fadd(a,a) }

@verified
@constant_time
fn _p384_ftriple(list<int> a) list<int> { _p384_fadd(_p384_fdouble(a),a) }

@verified
@constant_time
fn _p384_fquad(list<int> a) list<int> { _p384_fdouble(_p384_fdouble(a)) }

@verified
@constant_time
fn _p384_foct(list<int> a) list<int> { _p384_fdouble(_p384_fquad(a)) }

@verified
@constant_time
fn _p384_fzero(list<int> a) int {
   mut acc=0
   mut i=0
   while i<24 { acc=acc|a[i] i+=1 }
   def nonzero=acc|(0-acc)
   1-((nonzero>>63)&1)
}

@verified
@constant_time
fn _p384_point_select(list<int> a,list<int> b,int bit) list<int> {
   def mask=0-(bit&1)
   mut list<int> out=[0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0]
   mut i=0
   while i<72 { out[i]=a[i]^((a[i]^b[i])&mask) i+=1 }
   out
}

@verified
@constant_time
fn _p384_point_double(list<int> point) list<int> {
   def x=[point[0],point[1],point[2],point[3],point[4],point[5],point[6],point[7],point[8],point[9],point[10],point[11],point[12],point[13],point[14],point[15],point[16],point[17],point[18],point[19],point[20],point[21],point[22],point[23]]
   def y=[point[24],point[25],point[26],point[27],point[28],point[29],point[30],point[31],point[32],point[33],point[34],point[35],point[36],point[37],point[38],point[39],point[40],point[41],point[42],point[43],point[44],point[45],point[46],point[47]]
   def z=[point[48],point[49],point[50],point[51],point[52],point[53],point[54],point[55],point[56],point[57],point[58],point[59],point[60],point[61],point[62],point[63],point[64],point[65],point[66],point[67],point[68],point[69],point[70],point[71]]
   def delta=_p384_fmul(z,z)
   def gamma=_p384_fmul(y,y)
   def beta=_p384_fmul(x,gamma)
   def alpha=_p384_ftriple(_p384_fmul(_p384_fsub(x,delta),_p384_fadd(x,delta)))
   def x3=_p384_fsub(_p384_fmul(alpha,alpha),_p384_foct(beta))
   def y3=_p384_fsub(_p384_fmul(alpha,_p384_fsub(_p384_fquad(beta),x3)),_p384_foct(_p384_fmul(gamma,gamma)))
   def yz=_p384_fadd(y,z)
   def z3=_p384_fsub(_p384_fsub(_p384_fmul(yz,yz),gamma),delta)
   [x3[0],x3[1],x3[2],x3[3],x3[4],x3[5],x3[6],x3[7],x3[8],x3[9],x3[10],x3[11],x3[12],x3[13],x3[14],x3[15],x3[16],x3[17],x3[18],x3[19],x3[20],x3[21],x3[22],x3[23],y3[0],y3[1],y3[2],y3[3],y3[4],y3[5],y3[6],y3[7],y3[8],y3[9],y3[10],y3[11],y3[12],y3[13],y3[14],y3[15],y3[16],y3[17],y3[18],y3[19],y3[20],y3[21],y3[22],y3[23],z3[0],z3[1],z3[2],z3[3],z3[4],z3[5],z3[6],z3[7],z3[8],z3[9],z3[10],z3[11],z3[12],z3[13],z3[14],z3[15],z3[16],z3[17],z3[18],z3[19],z3[20],z3[21],z3[22],z3[23]]
}

@verified
@constant_time
fn _p384_point_add(list<int> left,list<int> right) list<int> {
   def x1=[left[0],left[1],left[2],left[3],left[4],left[5],left[6],left[7],left[8],left[9],left[10],left[11],left[12],left[13],left[14],left[15],left[16],left[17],left[18],left[19],left[20],left[21],left[22],left[23]]
   def y1=[left[24],left[25],left[26],left[27],left[28],left[29],left[30],left[31],left[32],left[33],left[34],left[35],left[36],left[37],left[38],left[39],left[40],left[41],left[42],left[43],left[44],left[45],left[46],left[47]]
   def z1=[left[48],left[49],left[50],left[51],left[52],left[53],left[54],left[55],left[56],left[57],left[58],left[59],left[60],left[61],left[62],left[63],left[64],left[65],left[66],left[67],left[68],left[69],left[70],left[71]]
   def x2=[right[0],right[1],right[2],right[3],right[4],right[5],right[6],right[7],right[8],right[9],right[10],right[11],right[12],right[13],right[14],right[15],right[16],right[17],right[18],right[19],right[20],right[21],right[22],right[23]]
   def y2=[right[24],right[25],right[26],right[27],right[28],right[29],right[30],right[31],right[32],right[33],right[34],right[35],right[36],right[37],right[38],right[39],right[40],right[41],right[42],right[43],right[44],right[45],right[46],right[47]]
   def z2=[right[48],right[49],right[50],right[51],right[52],right[53],right[54],right[55],right[56],right[57],right[58],right[59],right[60],right[61],right[62],right[63],right[64],right[65],right[66],right[67],right[68],right[69],right[70],right[71]]
   def z1z1=_p384_fmul(z1,z1)
   def z2z2=_p384_fmul(z2,z2)
   def u1=_p384_fmul(x1,z2z2)
   def u2=_p384_fmul(x2,z1z1)
   def s1=_p384_fmul(y1,_p384_fmul(z2,z2z2))
   def s2=_p384_fmul(y2,_p384_fmul(z1,z1z1))
   def h=_p384_fsub(u2,u1)
   def i=_p384_fquad(_p384_fmul(h,h))
   def j=_p384_fmul(h,i)
   def r=_p384_fdouble(_p384_fsub(s2,s1))
   def v=_p384_fmul(u1,i)
   def x3=_p384_fsub(_p384_fsub(_p384_fmul(r,r),j),_p384_fdouble(v))
   def y3=_p384_fsub(_p384_fmul(r,_p384_fsub(v,x3)),_p384_fdouble(_p384_fmul(s1,j)))
   def zsum=_p384_fadd(z1,z2)
   def z3=_p384_fmul(_p384_fsub(_p384_fsub(_p384_fmul(zsum,zsum),z1z1),z2z2),h)
   def generic=[x3[0],x3[1],x3[2],x3[3],x3[4],x3[5],x3[6],x3[7],x3[8],x3[9],x3[10],x3[11],x3[12],x3[13],x3[14],x3[15],x3[16],x3[17],x3[18],x3[19],x3[20],x3[21],x3[22],x3[23],y3[0],y3[1],y3[2],y3[3],y3[4],y3[5],y3[6],y3[7],y3[8],y3[9],y3[10],y3[11],y3[12],y3[13],y3[14],y3[15],y3[16],y3[17],y3[18],y3[19],y3[20],y3[21],y3[22],y3[23],z3[0],z3[1],z3[2],z3[3],z3[4],z3[5],z3[6],z3[7],z3[8],z3[9],z3[10],z3[11],z3[12],z3[13],z3[14],z3[15],z3[16],z3[17],z3[18],z3[19],z3[20],z3[21],z3[22],z3[23]]
   def zero=[0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0]
   def one=[1,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0]
   def infinity=[one[0],one[1],one[2],one[3],one[4],one[5],one[6],one[7],one[8],one[9],one[10],one[11],one[12],one[13],one[14],one[15],one[16],one[17],one[18],one[19],one[20],one[21],one[22],one[23],one[0],one[1],one[2],one[3],one[4],one[5],one[6],one[7],one[8],one[9],one[10],one[11],one[12],one[13],one[14],one[15],one[16],one[17],one[18],one[19],one[20],one[21],one[22],one[23],zero[0],zero[1],zero[2],zero[3],zero[4],zero[5],zero[6],zero[7],zero[8],zero[9],zero[10],zero[11],zero[12],zero[13],zero[14],zero[15],zero[16],zero[17],zero[18],zero[19],zero[20],zero[21],zero[22],zero[23]]
   def hzero=_p384_fzero(h)
   def same_y=_p384_fzero(_p384_fsub(s2,s1))
   def exceptional=hzero&(1-same_y)
   mut result=_p384_point_select(generic,infinity,exceptional)
   result=_p384_point_select(result,_p384_point_double(left),hzero&same_y)
   result=_p384_point_select(result,left,_p384_fzero(z2))
   _p384_point_select(result,right,_p384_fzero(z1))
}

@verified
@constant_time
fn _p384_scalar_mult(list<int> scalar,list<int> point) list<int> {
   def zero=[0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0]
   def one=[1,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0]
   def identity=[zero[0],zero[1],zero[2],zero[3],zero[4],zero[5],zero[6],zero[7],zero[8],zero[9],zero[10],zero[11],zero[12],zero[13],zero[14],zero[15],zero[16],zero[17],zero[18],zero[19],zero[20],zero[21],zero[22],zero[23],one[0],one[1],one[2],one[3],one[4],one[5],one[6],one[7],one[8],one[9],one[10],one[11],one[12],one[13],one[14],one[15],one[16],one[17],one[18],one[19],one[20],one[21],one[22],one[23],zero[0],zero[1],zero[2],zero[3],zero[4],zero[5],zero[6],zero[7],zero[8],zero[9],zero[10],zero[11],zero[12],zero[13],zero[14],zero[15],zero[16],zero[17],zero[18],zero[19],zero[20],zero[21],zero[22],zero[23]]
   mut acc=identity
   mut bit_index=383
   while bit_index>=0 {
      def doubled=_p384_point_double(acc)
      def added=_p384_point_add(doubled,point)
      def bit=(scalar[bit_index/16]>>(bit_index&15))&1
      acc=_p384_point_select(doubled,added,bit)
      bit_index-=1
   }
   acc
}

@verified
@constant_time
fn _p384_base_point() list<int> {
   [2743,29302,24120,14932,10604,48981,62045,21762,10808,33364,16864,23031,39832,35751,15202,28189,44404,62240,50974,36529,1335,48779,51746,43655,
      3679,37098,7548,31299,33181,7550,45518,2656,47296,46576,12563,59866,5244,10394,7613,63732,56361,37522,39103,23966,11375,38438,56906,13847,
      1,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0]
}

@verified
@constant_time
fn _p384_point_to_sec1(list<int> point) list<int> {
   def z=[point[48],point[49],point[50],point[51],point[52],point[53],point[54],point[55],point[56],point[57],point[58],point[59],point[60],point[61],point[62],point[63],point[64],point[65],point[66],point[67],point[68],point[69],point[70],point[71]]
   def zinv=_p384_field_inverse_fixed(z)
   def zinv2=_p384_mul_mod_field(zinv,zinv,_p384_field_modulus())
   def zinv3=_p384_mul_mod_field(zinv2,zinv,_p384_field_modulus())
   def x=[point[0],point[1],point[2],point[3],point[4],point[5],point[6],point[7],point[8],point[9],point[10],point[11],point[12],point[13],point[14],point[15],point[16],point[17],point[18],point[19],point[20],point[21],point[22],point[23]]
   def y=[point[24],point[25],point[26],point[27],point[28],point[29],point[30],point[31],point[32],point[33],point[34],point[35],point[36],point[37],point[38],point[39],point[40],point[41],point[42],point[43],point[44],point[45],point[46],point[47]]
   def ax=_p384_to_bytes(_p384_mul_mod_field(x,zinv2,_p384_field_modulus()))
   def ay=_p384_to_bytes(_p384_mul_mod_field(y,zinv3,_p384_field_modulus()))
   mut out=list(97)
   __list_set_len(out,97)
   out[0]=4
   mut i=0
   while i<48 { out[i+1]=ax[i] out[i+49]=ay[i] i+=1 }
   out
}

fn p384_public_key_sec1(any raw_scalar) list<int> {
   if !is_list(raw_scalar) || raw_scalar.len!=48 { return [] }
   def scalar=_p384_from_bytes(raw_scalar)
   def order=_p384_order_modulus()
   if scalar.len!=24 || _p384_lt(scalar,order)!=1 { return [] }
   mut nonzero=0
   mut i=0
   while i<24 { nonzero=nonzero|scalar[i] i+=1 }
   if nonzero==0 { return [] }
   _p384_point_to_sec1(_p384_scalar_mult(scalar,_p384_base_point()))
}

@verified
@constant_time
fn _p384_hmac(list<int> key,list<int> msg) list<int> { _sha384_hmac_fixed(key,msg) }

@verified
@constant_time
fn _p384_rfc6979_init(list<int> v,int marker,list<int> x,list<int> h) list<int> {
   mut list<int> out=[0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0]
   mut i=0
   while i<48 { out[i]=v[i] i+=1 }
   out[48]=marker
   i=0
   while i<48 { out[49+i]=x[i] out[97+i]=h[i] i+=1 }
   out
}

@verified
@constant_time
fn _p384_rfc6979_reject(list<int> v) list<int> {
   mut list<int> out=[0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0]
   mut i=0
   while i<48 { out[i]=v[i] i+=1 }
   out[48]=0
   out
}

@verified
@constant_time
fn _p384_from_bytes_fixed(list<int> raw) list<int> {
   mut list<int> out=[0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0]
   mut i=0
   while i<48 {
      def limb=23-i/2
      if (i&1)==0 { out[limb]=raw[i]<<8 } else { out[limb]=out[limb]|raw[i] }
      i+=1
   }
   out
}

@verified
@constant_time
fn _p384_nonce_rfc6979(list<int> private_scalar,list<int> digest) list<int> {
   def zero=[0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0]
   def ones=[1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1]
   def order=_p384_order_modulus()
   def reduced=_p384_select(_p384_sub(digest,order,order),digest,_p384_lt(digest,order))
   mut bx=_p384_to_bytes(private_scalar)
   mut bh=_p384_to_bytes(reduced)
   mut k=zero
   mut v=ones
   mut init_message=_p384_rfc6979_init(v,0,bx,bh)
   mut next_k=_p384_hmac(k,init_message)
   _=_p384_zeroize(k)
   k=next_k
   mut next_v=_p384_hmac(k,v)
   _=_p384_zeroize(v)
   v=next_v
   _=_p384_zeroize(init_message)
   init_message=_p384_rfc6979_init(v,1,bx,bh)
   next_k=_p384_hmac(k,init_message)
   _=_p384_zeroize(k) _=_p384_zeroize(init_message)
   k=next_k
   next_v=_p384_hmac(k,v)
   _=_p384_zeroize(v)
   v=next_v
   mut chosen=0
   mut selected=zero
   mut round=0
   while round<2 {
      next_v=_p384_hmac(k,v)
      _=_p384_zeroize(v)
      v=next_v
      mut candidate=_p384_from_bytes_fixed(v)
      def nonzero=_p384_nonzero(candidate)
      def valid=nonzero&_p384_lt(candidate,order)
      def take=valid&(1-chosen)
      selected=_p384_select(selected,candidate,take)
      chosen=chosen|valid
      _=_p384_zeroize(candidate)
      mut reject_message=_p384_rfc6979_reject(v)
      next_k=_p384_hmac(k,reject_message)
      _=_p384_zeroize(k) _=_p384_zeroize(reject_message)
      k=next_k
      next_v=_p384_hmac(k,v)
      _=_p384_zeroize(v)
      v=next_v
      round+=1
   }
   _=_p384_zeroize(bx) _=_p384_zeroize(bh)
   _=_p384_zeroize(k) _=_p384_zeroize(v) _=_p384_zeroize(init_message)
   selected
}

@verified
@constant_time
fn _p384_nonzero(list<int> value) int {
   mut acc=0
   mut i=0
   while i<24 { acc=acc|value[i] i+=1 }
   def nz=acc|(0-acc)
   (nz>>63)&1
}

@verified
@constant_time
fn _p384_sign_scalar_digest_fixed(list<int> raw_scalar,list<int> digest_bytes) list<int> {
   "Fixed-width private arithmetic; input shape and scalar range are checked by the wrapper."
   if raw_scalar.len!=48 || digest_bytes.len!=48 { return [] }
   mut d=_p384_from_bytes_fixed(raw_scalar)
   def order=_p384_order_modulus()
   def digest_raw=_p384_from_bytes_fixed(digest_bytes)
   def digest=_p384_select(_p384_sub(digest_raw,order,order),digest_raw,_p384_lt(digest_raw,order))
   mut nonce=_p384_nonce_rfc6979(d,digest_raw)
   mut point=_p384_scalar_mult(nonce,_p384_base_point())
   mut affine=_p384_point_to_sec1(point)
   mut list<int> xb=[0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0]
   mut xi=0
   while xi<48 { xb[xi]=affine[xi+1] xi+=1 }
   mut x=_p384_from_bytes_fixed(xb)
   mut r=_p384_select(_p384_sub(x,order,order),x,_p384_lt(x,order))
   mut kinv=_p384_scalar_inverse_fixed(nonce)
   mut rd=_p384_mul_mod_order(r,d,order)
   mut sum=_p384_add(digest,rd,order)
   mut sig_s=_p384_mul_mod_order(kinv,sum,order)
   mut rb=_p384_to_bytes(r)
   mut sb=_p384_to_bytes(sig_s)
   def valid=_p384_nonzero(nonce)&_p384_nonzero(r)&_p384_nonzero(sig_s)
   mut packed=list(97)
   __list_set_len(packed,97)
   packed[0]=valid
   mut i=0
   while i<48 { packed[i+1]=rb[i] packed[i+49]=sb[i] i+=1 }
   _=_p384_zeroize(d) _=_p384_zeroize(digest_raw) _=_p384_zeroize(digest)
   _=_p384_zeroize(nonce) _=_p384_zeroize(affine) _=_p384_zeroize(xb)
   _=_p384_zeroize(x) _=_p384_zeroize(r) _=_p384_zeroize(kinv)
   _=_p384_zeroize(rd) _=_p384_zeroize(sum) _=_p384_zeroize(sig_s)
   _=_p384_zeroize(rb) _=_p384_zeroize(sb)
   mut point_i=0
   while point_i<point.len { _=_p384_zeroize(point[point_i]) point_i+=1 }
   point=[]
   packed
}

fn p384_ecdsa_sign_sha384(any raw_scalar,any message) dict {
   "Sign with RFC 6979 and SHA-384; signature is fixed-width raw r||s (96 bytes)."
   if !is_list(raw_scalar) || raw_scalar.len!=48 { return {"ok":false,"signature":[]} }
   mut d=_p384_from_bytes(raw_scalar)
   def order=_p384_order_modulus()
   if d.len!=24 || _p384_lt(d,order)!=1 || _p384_nonzero(d)==0 {
      _=_p384_zeroize(d)
      return {"ok":false,"signature":[]}
   }
   def msg=is_str(message)?str_to_bytes(message):message
   if !is_list(msg) { _=_p384_zeroize(d) return {"ok":false,"signature":[]} }
   def digest_bytes=sha384_bytes(msg)
   if digest_bytes.len!=48 { _=_p384_zeroize(d) return {"ok":false,"signature":[]} }
   def packed=_p384_sign_scalar_digest_fixed(raw_scalar,digest_bytes)
   _=_p384_zeroize(d)
   if packed.len!=97 { return {"ok":false,"signature":[]} }
   mut signature=zero_list(96)
   mut i=0
   while i<96 { signature[i]=int(packed[i+1])&255 i+=1 }
   {"ok":int(packed[0])==1,"signature":signature}
}

fn _p384_inverse_api(any raw,bool scalar) list<int> {
   if !is_list(raw) || raw.len!=48 { return [] }
   def modulus=scalar?_p384_order_modulus():_p384_field_modulus()
   def value=_p384_from_bytes(raw)
   if value.len!=24 || _p384_lt(value,modulus)!=1 { return [] }
   mut nonzero=0
   mut i=0
   while i<24 { nonzero=nonzero|value[i] i+=1 }
   if nonzero==0 { return [] }
   def inverse=scalar ? _p384_scalar_inverse_fixed(value) : _p384_field_inverse_fixed(value)
   _p384_to_bytes(inverse)
}

fn p384_field_inverse(any value) list<int> { _p384_inverse_api(value,false) }

fn p384_scalar_inverse(any value) list<int> { _p384_inverse_api(value,true) }
