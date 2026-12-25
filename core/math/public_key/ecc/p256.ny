;; Fixed-width arithmetic for the NIST P-256 base field and scalar order.
;; The private-value kernels use fixed 16-limb loops and Montgomery reduction;
;; bigint helpers are variable-time and must not be used for private scalars.
;; This native module provides base-point public keys and RFC 6979 signatures;
;; TLS 1.3 P-256 CertificateVerify uses this signer. It clears owned scalar and
;; RFC 6979 lists before return, while hash-internal temporary copies remain
;; outside this module's zeroization control.
module core.math.public_key.ecc.p256(p256_field_add, p256_field_sub,
   p256_field_mul, p256_scalar_add, p256_scalar_sub, p256_scalar_mul,
   p256_scalar_inverse, p256_public_key_sec1, p256_ecdh_shared,
   p256_sign_rfc6979)
use core
use core.math.bin (zero_list)
use core.math.hash (sha256_hmac)

@verified
@constant_time
fn _p256_zeroize(list<int> buf) list<int> {
   rt_secure_zero_raw(buf,buf.len*8)
   buf
}

def P256_MASK=65535

@verified
@constant_time
fn _p256_field_modulus() list<int> {
   [65535,65535,65535,65535,65535,65535,0,0,0,0,0,0,1,0,65535,65535]
}

@verified
@constant_time
fn _p256_field_r2() list<int> {
   [3,0,0,0,65535,65535,65531,65535,65534,65535,65535,65535,65533,65535,4,0]
}

@verified
@constant_time
fn _p256_order_modulus() list<int> {
   [9553,64611,51906,62393,40580,42775,64173,48358,65535,65535,65535,65535,0,0,65535,65535]
}

@verified
@constant_time
fn _p256_order_r2() list<int> {
   [61090,48761,19605,33572,28582,18877,31132,18073,60505,11115,45625,10309,22048,62425,11668,26337]
}

def P256_ORDER_N0INV=48207

@verified
@constant_time
fn _p256_select(list<int> a, list<int> b, int bit) list<int> {
   def mask=0-(bit&1)
   mut list<int> out=[0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0]
   mut i=0
   while i<16 {
      out[i]=a[i]^((a[i]^b[i])&mask)
      i+=1
   }
   out
}

fn _p256_from_bytes(list<int> input) list<int> {
   if input.len!=32 { return [] }
   mut out=zero_list(16)
   mut i=0
   while i<32 {
      def b=int(input.get(i,0))
      if b<0 || b>255 { return [] }
      def limb=15-i/2
      if (i&1)==0 { out[limb]=b<<8 }
      else { out[limb]=out[limb]|b }
      i+=1
   }
   out
}

fn _p256_to_bytes(list<int> input) list<int> {
   if input.len!=16 { return [] }
   mut out=zero_list(32)
   mut i=0
   while i<16 {
      def limb=15-i
      out[2*i]=(input[limb]>>8)&255
      out[2*i+1]=input[limb]&255
      i+=1
   }
   out
}

@verified
@constant_time
fn _p256_canonical_bit(list<int> a, list<int> m) int {
   ;; Scan the full fixed-width value. The comparison result is accumulated
   ;; with masks, so valid secret scalars do not take a length-dependent path.
   mut less=0
   mut greater=0
   mut i=15
   while i>=0 {
      def active=1-(less|greater)
      def below=((a[i]-m[i])>>63)&1
      def above=((m[i]-a[i])>>63)&1
      less=less|(active&below)
      greater=greater|(active&above)
      i-=1
   }
   less
}

@verified
@constant_time
fn _p256_is_canonical(list<int> a, list<int> m) bool {
   _p256_canonical_bit(a,m)==1
}

@verified
@constant_time
fn _p256_add_mod(list<int> a, list<int> b, list<int> m) list<int> {
   mut list<int> sum=[0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0]
   mut carry=0
   mut i=0
   while i<16 {
      def v=a[i]+b[i]+carry
      sum[i]=v&P256_MASK
      carry=v>>16
      i+=1
   }
   sum[16]=carry
   mut list<int> diff=[0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0]
   mut borrow=0
   i=0
   while i<17 {
      mut mv=0
      if i<16 { mv=int(m[i]) }
      def v=sum[i]-mv-borrow
      diff[i]=v&P256_MASK
      borrow=(v>>63)&1
      i+=1
   }
   def mask=0-(1-borrow)
   mut list<int> out=[0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0]
   i=0
   while i<16 {
      out[i]=sum[i]^((sum[i]^diff[i])&mask)
      i+=1
   }
   out
}

@verified
@constant_time
fn _p256_sub_mod(list<int> a, list<int> b, list<int> m) list<int> {
   mut list<int> diff=[0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0]
   mut borrow=0
   mut i=0
   while i<16 {
      def v=a[i]-b[i]-borrow
      diff[i]=v&P256_MASK
      borrow=(v>>63)&1
      i+=1
   }
   mut list<int> with_mod=[0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0]
   mut carry=0
   i=0
   while i<16 {
      def v=diff[i]+m[i]+carry
      with_mod[i]=v&P256_MASK
      carry=v>>16
      i+=1
   }
   def mask=0-borrow
   mut list<int> out=[0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0]
   i=0
   while i<16 {
      out[i]=diff[i]^((diff[i]^with_mod[i])&mask)
      i+=1
   }
   out
}

@verified
@constant_time
fn _p256_mont_mul(list<int> a, list<int> b, list<int> m, int n0inv) list<int> {
   mut list<int> t=[0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0]
   mut i=0
   while i<16 {
      mut carry=0
      mut j=0
      while j<16 {
         def k=i+j
         def v=t[k]+a[i]*b[j]+carry
         t[k]=v&P256_MASK
         carry=v>>16
         j+=1
      }
      mut k=i+16
      while k<34 {
         def v=t[k]+carry
         t[k]=v&P256_MASK
         carry=v>>16
         k+=1
      }
      i+=1
   }
   i=0
   while i<16 {
      def q=(t[i]*n0inv)&P256_MASK
      mut carry=0
      mut j=0
      while j<16 {
         def k=i+j
         def v=t[k]+q*m[j]+carry
         t[k]=v&P256_MASK
         carry=v>>16
         j+=1
      }
      mut k=i+16
      while k<34 {
         def v=t[k]+carry
         t[k]=v&P256_MASK
         carry=v>>16
         k+=1
      }
      i+=1
   }
   mut list<int> candidate=[0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0]
   i=0
   while i<17 { candidate[i]=t[i+16] i+=1 }
   mut list<int> diff=[0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0]
   mut borrow=0
   i=0
   while i<17 {
      mut mv=0
      if i<16 { mv=int(m[i]) }
      def v=candidate[i]-mv-borrow
      diff[i]=v&P256_MASK
      borrow=(v>>63)&1
      i+=1
   }
   def mask=0-(1-borrow)
   mut list<int> out=[0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0]
   i=0
   while i<16 {
      out[i]=candidate[i]^((candidate[i]^diff[i])&mask)
      i+=1
   }
   out
}

fn _p256_operands(any aa, any bb, list<int> m) list<list<int>> {
   if !is_list(aa) || !is_list(bb) || aa.len!=32 || bb.len!=32 { return [] }
   def a=_p256_from_bytes(aa)
   def b=_p256_from_bytes(bb)
   if a.len!=16 || b.len!=16 || !_p256_is_canonical(a,m) || !_p256_is_canonical(b,m) { return [] }
   [a,b,m]
}

fn p256_field_add(any aa, any bb) list<int> {
   def values=_p256_operands(aa,bb,_p256_field_modulus())
   if values.len!=3 { return [] }
   _p256_to_bytes(_p256_add_mod(values[0],values[1],values[2]))
}

fn p256_field_sub(any aa, any bb) list<int> {
   def values=_p256_operands(aa,bb,_p256_field_modulus())
   if values.len!=3 { return [] }
   _p256_to_bytes(_p256_sub_mod(values[0],values[1],values[2]))
}

fn p256_field_mul(any aa, any bb) list<int> {
   def values=_p256_operands(aa,bb,_p256_field_modulus())
   if values.len!=3 { return [] }
   def a=values[0]
   def b=values[1]
   def m=values[2]
   def r2=_p256_field_r2()
   def a_mont=_p256_mont_mul(a,r2,m,1)
   def b_mont=_p256_mont_mul(b,r2,m,1)
   def product_mont=_p256_mont_mul(a_mont,b_mont,m,1)
   mut list<int> one_bytes=[0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,1]
   def product=_p256_mont_mul(product_mont,_p256_from_bytes(one_bytes),m,1)
   _p256_to_bytes(product)
}

fn p256_scalar_add(any aa, any bb) list<int> {
   def values=_p256_operands(aa,bb,_p256_order_modulus())
   if values.len!=3 { return [] }
   _p256_to_bytes(_p256_add_mod(values[0],values[1],values[2]))
}

fn p256_scalar_sub(any aa, any bb) list<int> {
   def values=_p256_operands(aa,bb,_p256_order_modulus())
   if values.len!=3 { return [] }
   _p256_to_bytes(_p256_sub_mod(values[0],values[1],values[2]))
}

@verified
@constant_time
fn _p256_scalar_mul_fixed(list<int> a,list<int> b) list<int> {
   def m=_p256_order_modulus()
   def a_mont=_p256_mont_mul(a,_p256_order_r2(),m,P256_ORDER_N0INV)
   def b_mont=_p256_mont_mul(b,_p256_order_r2(),m,P256_ORDER_N0INV)
   def product_mont=_p256_mont_mul(a_mont,b_mont,m,P256_ORDER_N0INV)
   mut list<int> one=[1,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0]
   _p256_mont_mul(product_mont,one,m,P256_ORDER_N0INV)
}

fn p256_scalar_mul(any aa, any bb) list<int> {
   def values=_p256_operands(aa,bb,_p256_order_modulus())
   if values.len!=3 { return [] }
   _p256_to_bytes(_p256_scalar_mul_fixed(values[0],values[1]))
}

@verified
@constant_time
fn _p256_scalar_inverse_fixed(list<int> a) list<int> {
   def m=_p256_order_modulus()
   def r2=_p256_order_r2()
   def n_minus_two=[9551,64611,51906,62393,40580,42775,64173,48358,65535,65535,65535,65535,0,0,65535,65535]
   mut list<int> one=[1,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0]
   def a_mont=_p256_mont_mul(a,r2,m,P256_ORDER_N0INV)
   mut list<int> acc=_p256_mont_mul(one,r2,m,P256_ORDER_N0INV)
   mut bit_index=255
   while bit_index>=0 {
      acc=_p256_mont_mul(acc,acc,m,P256_ORDER_N0INV)
      def bit=(n_minus_two[bit_index/16]>>(bit_index&15))&1
      def multiplied=_p256_mont_mul(acc,a_mont,m,P256_ORDER_N0INV)
      acc=_p256_select(acc,multiplied,bit)
      bit_index-=1
   }
   _p256_mont_mul(acc,one,m,P256_ORDER_N0INV)
}

fn p256_scalar_inverse(any raw) list<int> {
   if !is_list(raw) || raw.len!=32 { return [] }
   def a=_p256_from_bytes(raw)
   def m=_p256_order_modulus()
   if a.len!=16 || !_p256_is_canonical(a,m) { return [] }
   mut nonzero=0
   mut i=0
   while i<16 { nonzero=nonzero|a[i] i+=1 }
   if nonzero==0 { return [] }
   _p256_to_bytes(_p256_scalar_inverse_fixed(a))
}

@verified
@constant_time
fn _p256_field_inverse_fixed(list<int> a) list<int> {
   def m=_p256_field_modulus()
   def r2=_p256_field_r2()
   def p_minus_two=[65533,65535,65535,65535,65535,65535,0,0,0,0,0,0,1,0,65535,65535]
   mut list<int> one=[1,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0]
   ;; This helper receives an existing Montgomery-domain field element.
   def a_mont=a
   mut list<int> acc=_p256_mont_mul(one,r2,m,1)
   mut bit_index=255
   while bit_index>=0 {
      acc=_p256_mont_mul(acc,acc,m,1)
      def bit=(p_minus_two[bit_index/16]>>(bit_index&15))&1
      def multiplied=_p256_mont_mul(acc,a_mont,m,1)
      acc=_p256_select(acc,multiplied,bit)
      bit_index-=1
   }
   acc
}

@verified
@constant_time
fn _p256_fadd(list<int> a, list<int> b) list<int> {
   _p256_add_mod(a,b,_p256_field_modulus())
}

@verified
@constant_time
fn _p256_fsub(list<int> a, list<int> b) list<int> {
   _p256_sub_mod(a,b,_p256_field_modulus())
}

@verified
@constant_time
fn _p256_fmul(list<int> a, list<int> b) list<int> {
   _p256_mont_mul(a,b,_p256_field_modulus(),1)
}

@verified
@constant_time
fn _p256_fdouble(list<int> a) list<int> { _p256_fadd(a,a) }

@verified
@constant_time
fn _p256_ftriple(list<int> a) list<int> { _p256_fadd(_p256_fdouble(a),a) }

@verified
@constant_time
fn _p256_fquad(list<int> a) list<int> { _p256_fdouble(_p256_fdouble(a)) }

@verified
@constant_time
fn _p256_foct(list<int> a) list<int> { _p256_fdouble(_p256_fquad(a)) }

@verified
@constant_time
fn _p256_fzero(list<int> a) int {
   def acc=a[0]|a[1]|a[2]|a[3]|a[4]|a[5]|a[6]|a[7]|a[8]|a[9]|a[10]|a[11]|a[12]|a[13]|a[14]|a[15]
   def nonzero=acc|(0-acc)
   1-((nonzero>>63)&1)
}

@verified
@constant_time
fn _p256_point_select(list<int> a, list<int> b, int bit) list<int> {
   def mask=0-(bit&1)
   mut list<int> out=[0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,
      0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,
      0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0]
   mut i=0
   while i<48 {
      out[i]=a[i]^((a[i]^b[i])&mask)
      i+=1
   }
   out
}

@verified
@constant_time
fn _p256_point_double(list<int> point) list<int> {
   def x=[point[0],point[1],point[2],point[3],point[4],point[5],point[6],point[7],point[8],point[9],point[10],point[11],point[12],point[13],point[14],point[15]]
   def y=[point[16],point[17],point[18],point[19],point[20],point[21],point[22],point[23],point[24],point[25],point[26],point[27],point[28],point[29],point[30],point[31]]
   def z=[point[32],point[33],point[34],point[35],point[36],point[37],point[38],point[39],point[40],point[41],point[42],point[43],point[44],point[45],point[46],point[47]]
   def delta=_p256_fmul(z,z)
   def gamma=_p256_fmul(y,y)
   def beta=_p256_fmul(x,gamma)
   def alpha=_p256_ftriple(_p256_fmul(_p256_fsub(x,delta),_p256_fadd(x,delta)))
   def x3=_p256_fsub(_p256_fmul(alpha,alpha),_p256_foct(beta))
   def y3=_p256_fsub(_p256_fmul(alpha,_p256_fsub(_p256_fquad(beta),x3)),
      _p256_foct(_p256_fmul(gamma,gamma)))
   def yz=_p256_fadd(y,z)
   def z3=_p256_fsub(_p256_fsub(_p256_fmul(yz,yz),gamma),delta)
   [x3[0],x3[1],x3[2],x3[3],x3[4],x3[5],x3[6],x3[7],x3[8],x3[9],x3[10],x3[11],x3[12],x3[13],x3[14],x3[15],
      y3[0],y3[1],y3[2],y3[3],y3[4],y3[5],y3[6],y3[7],y3[8],y3[9],y3[10],y3[11],y3[12],y3[13],y3[14],y3[15],
      z3[0],z3[1],z3[2],z3[3],z3[4],z3[5],z3[6],z3[7],z3[8],z3[9],z3[10],z3[11],z3[12],z3[13],z3[14],z3[15]]
}

@verified
@constant_time
fn _p256_point_add(list<int> left, list<int> right) list<int> {
   def x1=[left[0],left[1],left[2],left[3],left[4],left[5],left[6],left[7],left[8],left[9],left[10],left[11],left[12],left[13],left[14],left[15]]
   def y1=[left[16],left[17],left[18],left[19],left[20],left[21],left[22],left[23],left[24],left[25],left[26],left[27],left[28],left[29],left[30],left[31]]
   def z1=[left[32],left[33],left[34],left[35],left[36],left[37],left[38],left[39],left[40],left[41],left[42],left[43],left[44],left[45],left[46],left[47]]
   def x2=[right[0],right[1],right[2],right[3],right[4],right[5],right[6],right[7],right[8],right[9],right[10],right[11],right[12],right[13],right[14],right[15]]
   def y2=[right[16],right[17],right[18],right[19],right[20],right[21],right[22],right[23],right[24],right[25],right[26],right[27],right[28],right[29],right[30],right[31]]
   def z2=[right[32],right[33],right[34],right[35],right[36],right[37],right[38],right[39],right[40],right[41],right[42],right[43],right[44],right[45],right[46],right[47]]
   def z1z1=_p256_fmul(z1,z1)
   def z2z2=_p256_fmul(z2,z2)
   def u1=_p256_fmul(x1,z2z2)
   def u2=_p256_fmul(x2,z1z1)
   def s1=_p256_fmul(y1,_p256_fmul(z2,z2z2))
   def s2=_p256_fmul(y2,_p256_fmul(z1,z1z1))
   def h=_p256_fsub(u2,u1)
   def i=_p256_fquad(_p256_fmul(h,h))
   def j=_p256_fmul(h,i)
   def r=_p256_fdouble(_p256_fsub(s2,s1))
   def v=_p256_fmul(u1,i)
   def x3=_p256_fsub(_p256_fsub(_p256_fmul(r,r),j),_p256_fdouble(v))
   def y3=_p256_fsub(_p256_fmul(r,_p256_fsub(v,x3)),
      _p256_fdouble(_p256_fmul(s1,j)))
   def zsum=_p256_fadd(z1,z2)
   def z3=_p256_fmul(_p256_fsub(_p256_fsub(_p256_fmul(zsum,zsum),z1z1),z2z2),h)
   def generic=[x3[0],x3[1],x3[2],x3[3],x3[4],x3[5],x3[6],x3[7],x3[8],x3[9],x3[10],x3[11],x3[12],x3[13],x3[14],x3[15],
      y3[0],y3[1],y3[2],y3[3],y3[4],y3[5],y3[6],y3[7],y3[8],y3[9],y3[10],y3[11],y3[12],y3[13],y3[14],y3[15],
      z3[0],z3[1],z3[2],z3[3],z3[4],z3[5],z3[6],z3[7],z3[8],z3[9],z3[10],z3[11],z3[12],z3[13],z3[14],z3[15]]
   mut list<int> zero=[0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0]
   mut list<int> one=[1,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0]
   def infinity=[one[0],one[1],one[2],one[3],one[4],one[5],one[6],one[7],one[8],one[9],one[10],one[11],one[12],one[13],one[14],one[15],
      one[0],one[1],one[2],one[3],one[4],one[5],one[6],one[7],one[8],one[9],one[10],one[11],one[12],one[13],one[14],one[15],
      zero[0],zero[1],zero[2],zero[3],zero[4],zero[5],zero[6],zero[7],zero[8],zero[9],zero[10],zero[11],zero[12],zero[13],zero[14],zero[15]]
   def hzero=_p256_fzero(h)
   def same_y=_p256_fzero(_p256_fsub(s2,s1))
   def exceptional=hzero&(1-same_y)
   mut result=_p256_point_select(generic,infinity,exceptional)
   result=_p256_point_select(result,_p256_point_double(left),hzero&same_y)
   result=_p256_point_select(result,left,_p256_fzero(z2))
   _p256_point_select(result,right,_p256_fzero(z1))
}

@verified
@constant_time
fn _p256_base_point_mont() list<int> {
   [5180,6313,12500,31207,46593,24557,38396,30138,9488,30562,29483,31227,21958,42295,24438,6288,
      22026,52885,21335,56818,58460,47641,47332,35658,62245,56609,34440,53992,23941,9608,65304,34161,
      1,0,0,0,0,0,65535,65535,65535,65535,65535,65535,65534,65535,0,0]
}

@verified
@constant_time
fn _p256_public_key_fixed(list<int> scalar) list<int> {
   _p256_scalar_mult_fixed(scalar,_p256_base_point_mont())
}

@verified
@constant_time
fn _p256_scalar_mult_fixed(list<int> scalar, list<int> point) list<int> {
   mut list<int> zero=[0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0]
   mut list<int> one=[1,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0]
   def identity=[zero[0],zero[1],zero[2],zero[3],zero[4],zero[5],zero[6],zero[7],zero[8],zero[9],zero[10],zero[11],zero[12],zero[13],zero[14],zero[15],
      one[0],one[1],one[2],one[3],one[4],one[5],one[6],one[7],one[8],one[9],one[10],one[11],one[12],one[13],one[14],one[15],
      zero[0],zero[1],zero[2],zero[3],zero[4],zero[5],zero[6],zero[7],zero[8],zero[9],zero[10],zero[11],zero[12],zero[13],zero[14],zero[15]]
   mut list<int> acc=identity
   mut bit_index=255
   while bit_index>=0 {
      mut doubled=_p256_point_double(acc)
      mut added=_p256_point_add(doubled,point)
      def bit=(scalar[bit_index/16]>>(bit_index&15))&1
      mut next=_p256_point_select(doubled,added,bit)
      acc=next
      bit_index-=1
   }
   acc
}

fn p256_public_key_sec1(any raw_scalar) list<int> {
   if !is_list(raw_scalar) || raw_scalar.len!=32 { return [] }
   mut scalar=_p256_from_bytes(raw_scalar)
   def n=_p256_order_modulus()
   if scalar.len!=16 || !_p256_is_canonical(scalar,n) { _=_p256_zeroize(scalar) return [] }
   mut nonzero=0
   mut i=0
   while i<16 { nonzero=nonzero|scalar[i] i+=1 }
   if nonzero==0 { _=_p256_zeroize(scalar) return [] }
   mut point=_p256_public_key_fixed(scalar)
   mut z=[point[32],point[33],point[34],point[35],point[36],point[37],point[38],point[39],point[40],point[41],point[42],point[43],point[44],point[45],point[46],point[47]]
   mut zinv=_p256_field_inverse_fixed(z)
   mut zinv2=_p256_fmul(zinv,zinv)
   mut px=[point[0],point[1],point[2],point[3],point[4],point[5],point[6],point[7],point[8],point[9],point[10],point[11],point[12],point[13],point[14],point[15]]
   mut py=[point[16],point[17],point[18],point[19],point[20],point[21],point[22],point[23],point[24],point[25],point[26],point[27],point[28],point[29],point[30],point[31]]
   mut x=_p256_fmul(px,zinv2)
   mut y=_p256_fmul(py,_p256_fmul(zinv2,zinv))
   mut list<int> one=[1,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0]
   mut xb=_p256_to_bytes(_p256_mont_mul(x,one,_p256_field_modulus(),1))
   mut yb=_p256_to_bytes(_p256_mont_mul(y,one,_p256_field_modulus(),1))
   mut out=[4]
   i=0
   while i<32 { out=out.append(xb[i]) i+=1 }
   i=0
   while i<32 { out=out.append(yb[i]) i+=1 }
   _=_p256_zeroize(scalar)
   _=_p256_zeroize(point)
   _=_p256_zeroize(z)
   _=_p256_zeroize(zinv)
   _=_p256_zeroize(zinv2)
   _=_p256_zeroize(px)
   _=_p256_zeroize(py)
   _=_p256_zeroize(x)
   _=_p256_zeroize(y)
   _=_p256_zeroize(xb)
   _=_p256_zeroize(yb)
   out
}

fn _p256_bytes_eq(list<int> a,list<int> b) bool {
   if a.len!=b.len { return false }
   mut diff=0
   mut i=0
   while i<a.len { diff=diff|(int(a[i])^int(b[i])) i+=1 }
   diff==0
}

fn p256_ecdh_shared(any raw_scalar,any raw_peer) list<int> {
   "Native P-256 ECDH with fixed 256-round secret-scalar multiplication."
   if !is_list(raw_scalar)||raw_scalar.len!=32||!is_list(raw_peer)||raw_peer.len!=65||int(raw_peer.get(0,0))!=4 { return [] }
   mut scalar=_p256_from_bytes(raw_scalar)
   def n=_p256_order_modulus()
   if scalar.len!=16||!_p256_is_canonical(scalar,n) { _=_p256_zeroize(scalar) return [] }
   mut scalar_nonzero=0
   mut i=0
   while i<16 { scalar_nonzero=scalar_nonzero|scalar[i] i+=1 }
   if scalar_nonzero==0 { _=_p256_zeroize(scalar) return [] }
   mut peer_x_bytes=zero_list(32)
   mut peer_y_bytes=zero_list(32)
   i=0
   while i<32 {
      peer_x_bytes[i]=int(raw_peer.get(i+1,0))
      peer_y_bytes[i]=int(raw_peer.get(i+33,0))
      i+=1
   }
   def p=_p256_field_modulus()
   def peer_x=_p256_from_bytes(peer_x_bytes)
   def peer_y=_p256_from_bytes(peer_y_bytes)
   if peer_x.len!=16||peer_y.len!=16||!_p256_is_canonical(peer_x,p)||!_p256_is_canonical(peer_y,p) {
      _=_p256_zeroize(scalar)
      return []
   }
   def r2=_p256_field_r2()
   def x_mont=_p256_mont_mul(peer_x,r2,p,1)
   def y_mont=_p256_mont_mul(peer_y,r2,p,1)
   def base=_p256_base_point_mont()
   def gx=[base[0],base[1],base[2],base[3],base[4],base[5],base[6],base[7],base[8],base[9],base[10],base[11],base[12],base[13],base[14],base[15]]
   def gy=[base[16],base[17],base[18],base[19],base[20],base[21],base[22],base[23],base[24],base[25],base[26],base[27],base[28],base[29],base[30],base[31]]
   def b=_p256_fadd(_p256_fsub(_p256_fmul(gy,gy),_p256_fmul(_p256_fmul(gx,gx),gx)),_p256_ftriple(gx))
   def peer_rhs=_p256_fadd(_p256_fsub(_p256_fmul(_p256_fmul(x_mont,x_mont),x_mont),_p256_ftriple(x_mont)),b)
   if !_p256_bytes_eq(_p256_fmul(y_mont,y_mont),peer_rhs) {
      _=_p256_zeroize(scalar)
      return []
   }
   mut list<int> one=[1,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0]
   def one_mont=_p256_mont_mul(one,r2,p,1)
   def peer=[x_mont[0],x_mont[1],x_mont[2],x_mont[3],x_mont[4],x_mont[5],x_mont[6],x_mont[7],x_mont[8],x_mont[9],x_mont[10],x_mont[11],x_mont[12],x_mont[13],x_mont[14],x_mont[15],
      y_mont[0],y_mont[1],y_mont[2],y_mont[3],y_mont[4],y_mont[5],y_mont[6],y_mont[7],y_mont[8],y_mont[9],y_mont[10],y_mont[11],y_mont[12],y_mont[13],y_mont[14],y_mont[15],
      one_mont[0],one_mont[1],one_mont[2],one_mont[3],one_mont[4],one_mont[5],one_mont[6],one_mont[7],one_mont[8],one_mont[9],one_mont[10],one_mont[11],one_mont[12],one_mont[13],one_mont[14],one_mont[15]]
   mut product=_p256_scalar_mult_fixed(scalar,peer)
   mut z=[product[32],product[33],product[34],product[35],product[36],product[37],product[38],product[39],product[40],product[41],product[42],product[43],product[44],product[45],product[46],product[47]]
   mut zinv=_p256_field_inverse_fixed(z)
   mut zinv2=_p256_fmul(zinv,zinv)
   def px=[product[0],product[1],product[2],product[3],product[4],product[5],product[6],product[7],product[8],product[9],product[10],product[11],product[12],product[13],product[14],product[15]]
   mut x=_p256_fmul(px,zinv2)
   mut shared=_p256_to_bytes(_p256_mont_mul(x,one,p,1))
   _=_p256_zeroize(scalar)
   _=_p256_zeroize(product)
   _=_p256_zeroize(z)
   _=_p256_zeroize(zinv)
   _=_p256_zeroize(zinv2)
   _=_p256_zeroize(px)
   _=_p256_zeroize(x)
   shared
}

fn _p256_cat3(list<int> a, list<int> b, list<int> c) list<int> {
   mut out=[]
   mut i=0
   while i<a.len { out=out.append(int(a[i])&255) i+=1 }
   i=0
   while i<b.len { out=out.append(int(b[i])&255) i+=1 }
   i=0
   while i<c.len { out=out.append(int(c[i])&255) i+=1 }
   out
}

fn _p256_rfc6979_k(list<int> private_bytes, list<int> hash_bytes) dict {
   def n=_p256_order_modulus()
   def digest=_p256_from_bytes(hash_bytes)
   def ge_n=1-_p256_is_canonical(digest,n)
   def reduced_hash=_p256_select(digest,_p256_sub_mod(digest,n,n),ge_n)
   def h1=_p256_to_bytes(reduced_hash)
   mut v=zero_list(32)
   mut k=zero_list(32)
   mut i=0
   while i<32 { v[i]=1 k[i]=0 i+=1 }
   k=sha256_hmac(k,_p256_cat3(v,[0],_p256_cat3(private_bytes,h1,[])))
   v=sha256_hmac(k,v)
   k=sha256_hmac(k,_p256_cat3(v,[1],_p256_cat3(private_bytes,h1,[])))
   v=sha256_hmac(k,v)
   mut list<int> selected=[0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0]
   mut found=0
   mut attempt=0
   while attempt<16 {
      v=sha256_hmac(k,v)
      def candidate=_p256_from_bytes(v)
      mut nonzero=0
      i=0
      while i<16 { nonzero=nonzero|candidate[i] i+=1 }
      def canonical_bit=_p256_canonical_bit(candidate,n)
      def nonzero_bit=((nonzero|(0-nonzero))>>63)&1
      def valid=canonical_bit*nonzero_bit
      def take=valid&(1-found)
      selected=_p256_select(selected,candidate,take)
      found=found|valid
      _=_p256_zeroize(candidate)
      k=sha256_hmac(k,_p256_cat3(v,[0],[]))
      v=sha256_hmac(k,v)
      attempt+=1
   }
   def selected_bytes=_p256_to_bytes(selected)
   _=_p256_zeroize(selected)
   _=_p256_zeroize(k)
   _=_p256_zeroize(v)
   {"ok":found==1,"k":selected_bytes,"bits2octets":h1}
}

fn _p256_der_integer(list<int> value) list<int> {
   mut first=0
   while first<31 && int(value[first])==0 { first+=1 }
   def needs_zero=(int(value[first])&128)!=0
   mut out=[2,(32-first)+(needs_zero?1:0)]
   if needs_zero { out=out.append(0) }
   mut i=first
   while i<32 { out=out.append(int(value[i])&255) i+=1 }
   out
}

fn _p256_der_signature(list<int> r, list<int> s) list<int> {
   def ri=_p256_der_integer(r)
   def si=_p256_der_integer(s)
   mut body=[]
   mut i=0
   while i<ri.len { body=body.append(ri[i]) i+=1 }
   i=0
   while i<si.len { body=body.append(si[i]) i+=1 }
   mut out=[0x30,body.len]
   i=0
   while i<body.len { out=out.append(body[i]) i+=1 }
   out
}

fn p256_sign_rfc6979(any private_value, any message_hash) dict {
   "Native deterministic P-256/SHA-256 ECDSA. The fixed-limb curve and scalar kernels are constant-time verified."
   if !is_list(private_value) || private_value.len!=32 || !is_list(message_hash) || message_hash.len!=32 {
      return {"ok":false,"der":[]}
   }
   mut d=_p256_from_bytes(private_value)
   def n=_p256_order_modulus()
   if d.len!=16 || !_p256_is_canonical(d,n) { _=_p256_zeroize(d) return {"ok":false,"der":[]} }
   mut d_nonzero=0
   mut i=0
   while i<16 { d_nonzero=d_nonzero|d[i] i+=1 }
   if d_nonzero==0 { _=_p256_zeroize(d) return {"ok":false,"der":[]} }
   def nonce=_p256_rfc6979_k(private_value,message_hash)
   if !nonce.get("ok",false) { _=_p256_zeroize(d) return {"ok":false,"der":[]} }
   mut k=nonce.get("k",[])
   def pub=p256_public_key_sec1(k)
   if pub.len!=65 { _=_p256_zeroize(k) _=_p256_zeroize(d) return {"ok":false,"der":[]} }
   mut list<int> x_bytes=zero_list(32)
   i=0
   while i<32 { x_bytes[i]=int(pub[i+1])&255 i+=1 }
   def x=_p256_from_bytes(x_bytes)
   def x_ge_n=1-_p256_is_canonical(x,n)
   def r_limbs=_p256_select(x,_p256_sub_mod(x,n,n),x_ge_n)
   def r=_p256_to_bytes(r_limbs)
   mut r_nonzero=0
   i=0
   while i<16 { r_nonzero=r_nonzero|r_limbs[i] i+=1 }
   if r_nonzero==0 { _=_p256_zeroize(k) _=_p256_zeroize(d) return {"ok":false,"der":[]} }
   mut rd_limbs=_p256_scalar_mul_fixed(r_limbs,d)
   mut rd=_p256_to_bytes(rd_limbs)
   mut h=nonce.get("bits2octets",[])
   mut sum_limbs=_p256_add_mod(_p256_from_bytes(h),rd_limbs,n)
   mut sum=_p256_to_bytes(sum_limbs)
   ;; RFC 6979 selected k only after a fixed-width nonzero/canonical scan.
   ;; Call the fixed-workspace inverse directly so the signer does not route
   ;; this secret nonce through the public-input wrapper's zero-value branch.
   mut kinv_limbs=_p256_scalar_inverse_fixed(_p256_from_bytes(k))
   mut kinv=_p256_to_bytes(kinv_limbs)
   _=_p256_zeroize(k)
   mut s_result_limbs=_p256_scalar_mul_fixed(kinv_limbs,sum_limbs)
   mut s=_p256_to_bytes(s_result_limbs)
   _=_p256_zeroize(kinv_limbs)
   _=_p256_zeroize(s_result_limbs)
   _=_p256_zeroize(sum_limbs)
   _=_p256_zeroize(rd_limbs)
   _=_p256_zeroize(h)
   _=_p256_zeroize(rd)
   _=_p256_zeroize(sum)
   _=_p256_zeroize(kinv)
   _=_p256_zeroize(d)
   if s.len!=32 { _=_p256_zeroize(s) return {"ok":false,"der":[]} }
   def s_limbs=_p256_from_bytes(s)
   mut s_nonzero=0
   i=0
   while i<16 { s_nonzero=s_nonzero|s_limbs[i] i+=1 }
   if s_nonzero==0 { _=_p256_zeroize(s_limbs) _=_p256_zeroize(s) return {"ok":false,"der":[]} }
   _=_p256_zeroize(s_limbs)
   {"ok":true,"r":r,"s":s,"der":_p256_der_signature(r,s)}
}
