;; Native constant-time fixed-width NIST P-521 arithmetic and ECDSA signing.
module core.math.public_key.ecc.p521(
   p521_field_add,p521_field_sub,p521_field_mul,
   p521_scalar_add,p521_scalar_sub,p521_scalar_mul,
   p521_field_inverse,p521_scalar_inverse,
   p521_public_key_sec1,p521_ecdsa_sign_sha512)
use core
use core.math.hash (sha512_bytes,_sha512_hmac_fixed)
use core.math.bin (str_to_bytes)

@verified
@constant_time
fn _p521_zeroize(list<int> buf) list<int> {
   rt_secure_zero_raw(buf,buf.len*8)
   buf
}

def P521_MASK=65535
def P521_ORDER_N0INV=38343

@verified
@constant_time
fn _p521_field_r2() list<int> {
   [16384,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0]
}

@verified
@constant_time
fn _p521_order_r2() list<int> {
   [64440,22208,21512,13596,16311,17058,7494,12018,5918,59793,44454,36439,13699,38371,2687,18289,53565,53235,26556,43237,28001,23500,3397,18733,977,11662,14397,35908,15102,23386,41882,913,490]
}

@verified
@constant_time
fn _p521_field_modulus() list<int> {
   [65535,65535,65535,65535,65535,65535,65535,65535,65535,65535,65535,65535,65535,65535,65535,65535,65535,65535,65535,65535,65535,65535,65535,65535,65535,65535,65535,65535,65535,65535,65535,65535,511]
}

@verified
@constant_time
fn _p521_order_modulus() list<int> {
   [25609,37176,46878,47983,18350,35228,51640,15285,42448,63241,328,32716,38507,48943,34691,20870,65530,65535,65535,65535,65535,65535,65535,65535,65535,65535,65535,65535,65535,65535,65535,65535,511]
}

@verified
@constant_time
fn _p521_select(list<int> a,list<int> b,int bit) list<int> {
   def mask=0-(bit&1)
   mut list<int> out=[0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0]
   mut i=0
   while i<33 { out[i]=a[i]^((a[i]^b[i])&mask) i+=1 }
   out
}

fn _p521_from_bytes(any raw) list<int> {
   if !is_list(raw) || raw.len!=66 { return [] }
   mut list<int> out=[0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0]
   mut i=0
   while i<66 {
      def b=int(raw.get(i,0))
      if b<0 || b>255 { return [] }
      def limb=32-i/2
      if (i&1)==0 { out[limb]=b<<8 } else { out[limb]=out[limb]|b }
      i+=1
   }
   out
}

@verified
@constant_time
fn _p521_to_bytes(list<int> raw) list<int> {
   if raw.len!=33 { return [] }
   mut list<int> out=[0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0]
   mut i=0
   while i<33 {
      def limb=32-i
      out[2*i]=(raw[limb]>>8)&255
      out[2*i+1]=raw[limb]&255
      i+=1
   }
   out
}

@verified
@constant_time
fn _p521_lt(list<int> a,list<int> b) int {
   mut less=0
   mut greater=0
   mut i=32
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
fn _p521_add(list<int> a,list<int> b,list<int> m) list<int> {
   mut list<int> sum=[0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0]
   mut carry=0
   mut i=0
   while i<33 {
      def v=a[i]+b[i]+carry
      sum[i]=v&P521_MASK
      carry=v>>16
      i+=1
   }
   sum[33]=carry
   mut list<int> diff=[0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0]
   mut borrow=0
   i=0
   while i<34 {
      mut mv=0
      if i<33 { mv=int(m[i]) }
      def v=sum[i]-mv-borrow
      diff[i]=v&P521_MASK
      borrow=(v>>63)&1
      i+=1
   }
   def mask=0-(1-borrow)
   mut list<int> out=[0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0]
   i=0
   while i<33 { out[i]=sum[i]^((sum[i]^diff[i])&mask) i+=1 }
   out
}

@verified
@constant_time
fn _p521_sub(list<int> a,list<int> b,list<int> m) list<int> {
   mut list<int> diff=[0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0]
   mut borrow=0
   mut i=0
   while i<33 {
      def v=a[i]-b[i]-borrow
      diff[i]=v&P521_MASK
      borrow=(v>>63)&1
      i+=1
   }
   mut list<int> with_mod=[0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0]
   mut carry=0
   i=0
   while i<33 {
      def v=diff[i]+m[i]+carry
      with_mod[i]=v&P521_MASK
      carry=v>>16
      i+=1
   }
   def mask=0-borrow
   mut list<int> out=[0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0]
   i=0
   while i<33 { out[i]=diff[i]^((diff[i]^with_mod[i])&mask) i+=1 }
   out
}

fn _p521_op(any aa,any bb,bool scalar) list<list<int>> {
   if !is_list(aa) || !is_list(bb) || aa.len!=66 || bb.len!=66 { return [] }
   def m=scalar?_p521_order_modulus():_p521_field_modulus()
   def a=_p521_from_bytes(aa)
   def b=_p521_from_bytes(bb)
   if a.len!=33 || b.len!=33 || _p521_lt(a,m)!=1 || _p521_lt(b,m)!=1 { return [] }
   [a,b,m]
}

fn _p521_add_api(any a,any b,bool scalar) list<int> {
   def v=_p521_op(a,b,scalar)
   if v.len!=3 { return [] }
   _p521_to_bytes(_p521_add(v[0],v[1],v[2]))
}

fn _p521_sub_api(any a,any b,bool scalar) list<int> {
   def v=_p521_op(a,b,scalar)
   if v.len!=3 { return [] }
   _p521_to_bytes(_p521_sub(v[0],v[1],v[2]))
}

@verified
@constant_time
fn _p521_mul_mod(list<int> left,list<int> right,list<int> modulus) list<int> {
   mut list<int> acc=[0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0]
   mut addend=left
   mut bit_index=0
   while bit_index<521 {
      def bit=(right[bit_index/16]>>(bit_index&15))&1
      def sum=_p521_add(acc,addend,modulus)
      acc=_p521_select(acc,sum,bit)
      addend=_p521_add(addend,addend,modulus)
      bit_index+=1
   }
   acc
}

@verified
@constant_time
fn _p521_mont_mul_candidate(list<int> a,list<int> b,list<int> modulus,int n0inv) list<int> {
   mut list<int> t=[0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0]
   mut i=0
   while i<33 {
      mut carry=0
      mut j=0
      while j<33 {
         def k=i+j
         def v=t[k]+a[i]*b[j]+carry
         t[k]=v&P521_MASK
         carry=v>>16
         j+=1
      }
      mut k=i+33
      while k<68 { def v=t[k]+carry t[k]=v&P521_MASK carry=v>>16 k+=1 }
      i+=1
   }
   i=0
   while i<33 {
      def q=(t[i]*n0inv)&P521_MASK
      mut carry=0
      mut j=0
      while j<33 {
         def k=i+j
         def v=t[k]+q*modulus[j]+carry
         t[k]=v&P521_MASK
         carry=v>>16
         j+=1
      }
      mut k=i+33
      while k<68 { def v=t[k]+carry t[k]=v&P521_MASK carry=v>>16 k+=1 }
      i+=1
   }
   mut list<int> candidate=[0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0]
   i=0
   while i<34 { candidate[i]=t[i+33] i+=1 }
   mut list<int> diff=[0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0]
   mut borrow=0
   i=0
   while i<34 {
      mut mv=0
      if i<33 { mv=int(modulus[i]) }
      def v=candidate[i]-mv-borrow
      diff[i]=v&P521_MASK
      borrow=(v>>63)&1
      i+=1
   }
   def mask=0-(1-borrow)
   mut list<int> out=[0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0]
   i=0
   while i<33 { out[i]=candidate[i]^((candidate[i]^diff[i])&mask) i+=1 }
   out
}

@verified
@constant_time
fn _p521_mont_mod_candidate(list<int> left,list<int> right,list<int> modulus,list<int> r2,int n0inv) list<int> {
   def a=_p521_mont_mul_candidate(left,r2,modulus,n0inv)
   def b=_p521_mont_mul_candidate(right,r2,modulus,n0inv)
   def product=_p521_mont_mul_candidate(a,b,modulus,n0inv)
   def one=[1,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0]
   _p521_mont_mul_candidate(product,one,modulus,n0inv)
}

@verified
@constant_time
fn _p521_mul_mod_field(list<int> a,list<int> b,list<int> modulus) list<int> {
   _p521_mont_mod_candidate(a,b,modulus,_p521_field_r2(),1)
}

@verified
@constant_time
fn _p521_mul_mod_order(list<int> a,list<int> b,list<int> modulus) list<int> {
   _p521_mont_mod_candidate(a,b,modulus,_p521_order_r2(),P521_ORDER_N0INV)
}

fn _p521_mul_api(any aa,any bb,bool scalar) list<int> {
   def v=_p521_op(aa,bb,scalar)
   if v.len!=3 { return [] }
   _p521_to_bytes(scalar?_p521_mul_mod_order(v[0],v[1],v[2]):_p521_mul_mod_field(v[0],v[1],v[2]))
}

fn p521_field_add(any a,any b) list<int> { _p521_add_api(a,b,false) }

fn p521_field_sub(any a,any b) list<int> { _p521_sub_api(a,b,false) }

fn p521_field_mul(any a,any b) list<int> { _p521_mul_api(a,b,false) }

fn p521_scalar_add(any a,any b) list<int> { _p521_add_api(a,b,true) }

fn p521_scalar_sub(any a,any b) list<int> { _p521_sub_api(a,b,true) }

fn p521_scalar_mul(any a,any b) list<int> { _p521_mul_api(a,b,true) }

@verified
@constant_time
fn _p521_field_inverse_fixed(list<int> value) list<int> {
   def modulus=_p521_field_modulus()
   def exponent=[65533,65535,65535,65535,65535,65535,65535,65535,65535,65535,65535,65535,65535,65535,65535,65535,65535,65535,65535,65535,65535,65535,65535,65535,65535,65535,65535,65535,65535,65535,65535,65535,511]
   mut list<int> acc=[1,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0]
   mut bit_index=520
   while bit_index>=0 {
      acc=_p521_mul_mod_field(acc,acc,modulus)
      def bit=(exponent[bit_index/16]>>(bit_index&15))&1
      def product=_p521_mul_mod_field(acc,value,modulus)
      acc=_p521_select(acc,product,bit)
      bit_index-=1
   }
   acc
}

@verified
@constant_time
fn _p521_scalar_inverse_fixed(list<int> value) list<int> {
   def modulus=_p521_order_modulus()
   def exponent=[25607,37176,46878,47983,18350,35228,51640,15285,42448,63241,328,32716,38507,48943,34691,20870,65530,65535,65535,65535,65535,65535,65535,65535,65535,65535,65535,65535,65535,65535,65535,65535,511]
   mut list<int> acc=[1,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0]
   mut bit_index=520
   while bit_index>=0 {
      acc=_p521_mul_mod_order(acc,acc,modulus)
      def bit=(exponent[bit_index/16]>>(bit_index&15))&1
      def product=_p521_mul_mod_order(acc,value,modulus)
      acc=_p521_select(acc,product,bit)
      bit_index-=1
   }
   acc
}

fn _p521_inverse_api(any raw,bool scalar) list<int> {
   if !is_list(raw) || raw.len!=66 { return [] }
   def modulus=scalar?_p521_order_modulus():_p521_field_modulus()
   def value=_p521_from_bytes(raw)
   if value.len!=33 || _p521_lt(value,modulus)!=1 { return [] }
   mut nonzero=0
   mut i=0
   while i<33 { nonzero=nonzero|value[i] i+=1 }
   if nonzero==0 { return [] }
   def inverse=scalar?_p521_scalar_inverse_fixed(value):_p521_field_inverse_fixed(value)
   _p521_to_bytes(inverse)
}

fn p521_field_inverse(any value) list<int> { _p521_inverse_api(value,false) }

fn p521_scalar_inverse(any value) list<int> { _p521_inverse_api(value,true) }

@verified
@constant_time
fn _p521_zeros33() list<int> { [0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0] }

@verified
@constant_time
fn _p521_zeros64() list<int> { [0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0] }

@verified
@constant_time
fn _p521_ones64() list<int> { [1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1] }

@verified
@constant_time
fn _p521_zeros66() list<int> { [0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0] }

@verified
@constant_time
fn _p521_zeros99() list<int> { [0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0] }

@verified
@constant_time
fn _p521_zeros133() list<int> { [0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0] }

@verified
@constant_time
fn _p521_zeros197() list<int> { [0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0] }

@verified
@constant_time
fn _p521_zeros65() list<int> { [0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0] }

@verified
@constant_time
fn _p521_fadd(list<int> a,list<int> b) list<int> { _p521_add(a,b,_p521_field_modulus()) }

@verified
@constant_time
fn _p521_fsub(list<int> a,list<int> b) list<int> { _p521_sub(a,b,_p521_field_modulus()) }

@verified
@constant_time
fn _p521_fmul(list<int> a,list<int> b) list<int> { _p521_mul_mod_field(a,b,_p521_field_modulus()) }

@verified
@constant_time
fn _p521_fdouble(list<int> a) list<int> { _p521_fadd(a,a) }

@verified
@constant_time
fn _p521_ftriple(list<int> a) list<int> { _p521_fadd(_p521_fdouble(a),a) }

@verified
@constant_time
fn _p521_fquad(list<int> a) list<int> { _p521_fdouble(_p521_fdouble(a)) }

@verified
@constant_time
fn _p521_foct(list<int> a) list<int> { _p521_fdouble(_p521_fquad(a)) }

@verified
@constant_time
fn _p521_fzero(list<int> a) int {
   mut acc=0
   mut i=0
   while i<33 { acc=acc|a[i] i+=1 }
   def nonzero=acc|(0-acc)
   1-((nonzero>>63)&1)
}

@verified
@constant_time
fn _p521_coord_x(list<int> point) list<int> {
   [point[0],point[1],point[2],point[3],point[4],point[5],point[6],point[7],point[8],point[9],point[10],point[11],point[12],point[13],point[14],point[15],point[16],point[17],point[18],point[19],point[20],point[21],point[22],point[23],point[24],point[25],point[26],point[27],point[28],point[29],point[30],point[31],point[32]]
}

@verified
@constant_time
fn _p521_coord_y(list<int> point) list<int> {
   [point[33],point[34],point[35],point[36],point[37],point[38],point[39],point[40],point[41],point[42],point[43],point[44],point[45],point[46],point[47],point[48],point[49],point[50],point[51],point[52],point[53],point[54],point[55],point[56],point[57],point[58],point[59],point[60],point[61],point[62],point[63],point[64],point[65]]
}

@verified
@constant_time
fn _p521_coord_z(list<int> point) list<int> {
   [point[66],point[67],point[68],point[69],point[70],point[71],point[72],point[73],point[74],point[75],point[76],point[77],point[78],point[79],point[80],point[81],point[82],point[83],point[84],point[85],point[86],point[87],point[88],point[89],point[90],point[91],point[92],point[93],point[94],point[95],point[96],point[97],point[98]]
}

@verified
@constant_time
fn _p521_pack_point(list<int> x,list<int> y,list<int> z) list<int> {
   [x[0],x[1],x[2],x[3],x[4],x[5],x[6],x[7],x[8],x[9],x[10],x[11],x[12],x[13],x[14],x[15],x[16],x[17],x[18],x[19],x[20],x[21],x[22],x[23],x[24],x[25],x[26],x[27],x[28],x[29],x[30],x[31],x[32],y[0],y[1],y[2],y[3],y[4],y[5],y[6],y[7],y[8],y[9],y[10],y[11],y[12],y[13],y[14],y[15],y[16],y[17],y[18],y[19],y[20],y[21],y[22],y[23],y[24],y[25],y[26],y[27],y[28],y[29],y[30],y[31],y[32],z[0],z[1],z[2],z[3],z[4],z[5],z[6],z[7],z[8],z[9],z[10],z[11],z[12],z[13],z[14],z[15],z[16],z[17],z[18],z[19],z[20],z[21],z[22],z[23],z[24],z[25],z[26],z[27],z[28],z[29],z[30],z[31],z[32]]
}

@verified
@constant_time
fn _p521_point_select(list<int> a,list<int> b,int bit) list<int> {
   def mask=0-(bit&1)
   mut list<int> out=[0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0]
   mut i=0
   while i<99 { out[i]=a[i]^((a[i]^b[i])&mask) i+=1 }
   out
}

@verified
@constant_time
fn _p521_point_double(list<int> point) list<int> {
   def x=_p521_coord_x(point)
   def y=_p521_coord_y(point)
   def z=_p521_coord_z(point)
   def delta=_p521_fmul(z,z)
   def gamma=_p521_fmul(y,y)
   def beta=_p521_fmul(x,gamma)
   def alpha=_p521_ftriple(_p521_fmul(_p521_fsub(x,delta),_p521_fadd(x,delta)))
   def x3=_p521_fsub(_p521_fmul(alpha,alpha),_p521_foct(beta))
   def y3=_p521_fsub(_p521_fmul(alpha,_p521_fsub(_p521_fquad(beta),x3)),_p521_foct(_p521_fmul(gamma,gamma)))
   def yz=_p521_fadd(y,z)
   def z3=_p521_fsub(_p521_fsub(_p521_fmul(yz,yz),gamma),delta)
   _p521_pack_point(x3,y3,z3)
}

@verified
@constant_time
fn _p521_point_add(list<int> left,list<int> right) list<int> {
   def x1=_p521_coord_x(left)
   def y1=_p521_coord_y(left)
   def z1=_p521_coord_z(left)
   def x2=_p521_coord_x(right)
   def y2=_p521_coord_y(right)
   def z2=_p521_coord_z(right)
   def z1z1=_p521_fmul(z1,z1)
   def z2z2=_p521_fmul(z2,z2)
   def u1=_p521_fmul(x1,z2z2)
   def u2=_p521_fmul(x2,z1z1)
   def s1=_p521_fmul(y1,_p521_fmul(z2,z2z2))
   def s2=_p521_fmul(y2,_p521_fmul(z1,z1z1))
   def h=_p521_fsub(u2,u1)
   def ii=_p521_fquad(_p521_fmul(h,h))
   def j=_p521_fmul(h,ii)
   def rr=_p521_fdouble(_p521_fsub(s2,s1))
   def v=_p521_fmul(u1,ii)
   def x3=_p521_fsub(_p521_fsub(_p521_fmul(rr,rr),j),_p521_fdouble(v))
   def y3=_p521_fsub(_p521_fmul(rr,_p521_fsub(v,x3)),_p521_fdouble(_p521_fmul(s1,j)))
   def zsum=_p521_fadd(z1,z2)
   def z3=_p521_fmul(_p521_fsub(_p521_fsub(_p521_fmul(zsum,zsum),z1z1),z2z2),h)
   def generic=_p521_pack_point(x3,y3,z3)
   def zero=[0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0]
   def one=[1,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0]
   def infinity=_p521_pack_point(one,one,zero)
   def hzero=_p521_fzero(h)
   def same_y=_p521_fzero(_p521_fsub(s2,s1))
   mut result=_p521_point_select(generic,infinity,hzero&(1-same_y))
   result=_p521_point_select(result,_p521_point_double(left),hzero&same_y)
   result=_p521_point_select(result,left,_p521_fzero(z2))
   _p521_point_select(result,right,_p521_fzero(z1))
}

@verified
@constant_time
fn _p521_base_point() list<int> {
   def x=[48486,49893,32305,63870,17051,34154,46017,13128,43230,41727,49447,65053,22824,61415,24183,41291,15802,27469,44896,63528,46369,1343,33081,40036,46146,9109,52070,40510,59853,1028,1719,34190,198]
   def y=[26192,40913,38006,35006,49728,41586,28806,13628,1889,16301,47361,50512,9792,24308,29337,38894,26156,10046,48407,6063,17512,22427,17481,39157,7129,11389,24500,23690,49156,39483,27256,14633,280]
   def z=[1,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0]
   _p521_pack_point(x,y,z)
}

@verified
@constant_time
fn _p521_scalar_mult(list<int> scalar,list<int> point) list<int> {
   def zero=[0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0]
   def one=[1,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0]
   def identity=_p521_pack_point(zero,one,zero)
   mut acc=identity
   mut bit_index=520
   while bit_index>=0 {
      def doubled=_p521_point_double(acc)
      def added=_p521_point_add(doubled,point)
      def bit=(scalar[bit_index/16]>>(bit_index&15))&1
      acc=_p521_point_select(doubled,added,bit)
      bit_index-=1
   }
   acc
}

@verified
@constant_time
fn _p521_point_to_sec1(list<int> point) list<int> {
   def z=_p521_coord_z(point)
   def zinv=_p521_field_inverse_fixed(z)
   def zinv2=_p521_mul_mod_field(zinv,zinv,_p521_field_modulus())
   def zinv3=_p521_mul_mod_field(zinv2,zinv,_p521_field_modulus())
   def x=_p521_coord_x(point)
   def y=_p521_coord_y(point)
   def ax=_p521_to_bytes(_p521_mul_mod_field(x,zinv2,_p521_field_modulus()))
   def ay=_p521_to_bytes(_p521_mul_mod_field(y,zinv3,_p521_field_modulus()))
   [4,ax[0],ax[1],ax[2],ax[3],ax[4],ax[5],ax[6],ax[7],ax[8],ax[9],ax[10],ax[11],ax[12],ax[13],ax[14],ax[15],ax[16],ax[17],ax[18],ax[19],ax[20],ax[21],ax[22],ax[23],ax[24],ax[25],ax[26],ax[27],ax[28],ax[29],ax[30],ax[31],ax[32],ax[33],ax[34],ax[35],ax[36],ax[37],ax[38],ax[39],ax[40],ax[41],ax[42],ax[43],ax[44],ax[45],ax[46],ax[47],ax[48],ax[49],ax[50],ax[51],ax[52],ax[53],ax[54],ax[55],ax[56],ax[57],ax[58],ax[59],ax[60],ax[61],ax[62],ax[63],ax[64],ax[65],ay[0],ay[1],ay[2],ay[3],ay[4],ay[5],ay[6],ay[7],ay[8],ay[9],ay[10],ay[11],ay[12],ay[13],ay[14],ay[15],ay[16],ay[17],ay[18],ay[19],ay[20],ay[21],ay[22],ay[23],ay[24],ay[25],ay[26],ay[27],ay[28],ay[29],ay[30],ay[31],ay[32],ay[33],ay[34],ay[35],ay[36],ay[37],ay[38],ay[39],ay[40],ay[41],ay[42],ay[43],ay[44],ay[45],ay[46],ay[47],ay[48],ay[49],ay[50],ay[51],ay[52],ay[53],ay[54],ay[55],ay[56],ay[57],ay[58],ay[59],ay[60],ay[61],ay[62],ay[63],ay[64],ay[65]]
}

fn p521_public_key_sec1(any raw_scalar) list<int> {
   if !is_list(raw_scalar) || raw_scalar.len!=66 { return [] }
   def scalar=_p521_from_bytes(raw_scalar)
   def order=_p521_order_modulus()
   if scalar.len!=33 || _p521_lt(scalar,order)!=1 { return [] }
   mut nonzero=0
   mut i=0
   while i<33 { nonzero=nonzero|scalar[i] i+=1 }
   if nonzero==0 { return [] }
   _p521_point_to_sec1(_p521_scalar_mult(scalar,_p521_base_point()))
}

@verified
@constant_time
fn _p521_hmac(list<int> key,list<int> msg) list<int> { _sha512_hmac_fixed(key,msg) }

@verified
@constant_time
fn _p521_rfc6979_init(list<int> v,int marker,list<int> x,list<int> h) list<int> {
   mut list<int> out=[0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0]
   mut i=0
   while i<64 { out[i]=v[i] i+=1 }
   out[64]=marker
   i=0
   while i<66 { out[65+i]=x[i] out[131+i]=h[i] i+=1 }
   out
}

@verified
@constant_time
fn _p521_rfc6979_reject(list<int> v) list<int> {
   mut list<int> out=[0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0]
   mut i=0
   while i<64 { out[i]=v[i] i+=1 }
   out[64]=0
   out
}

@verified
@constant_time
fn _p521_from_bytes_fixed(list<int> raw) list<int> {
   mut list<int> out=[0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0]
   mut i=0
   while i<raw.len {
      def limb=32-(i+66-raw.len)/2
      if ((i+66-raw.len)&1)==0 { out[limb]=raw[i]<<8 } else { out[limb]=out[limb]|raw[i] }
      i+=1
   }
   out
}

@verified
@constant_time
fn _p521_nonce_candidate(list<int> first,list<int> second) list<int> {
   _p521_from_bytes_fixed([(first[0]>>7),((first[0]<<1)|(first[1]>>7)),((first[1]<<1)|(first[2]>>7)),((first[2]<<1)|(first[3]>>7)),((first[3]<<1)|(first[4]>>7)),((first[4]<<1)|(first[5]>>7)),((first[5]<<1)|(first[6]>>7)),((first[6]<<1)|(first[7]>>7)),((first[7]<<1)|(first[8]>>7)),((first[8]<<1)|(first[9]>>7)),((first[9]<<1)|(first[10]>>7)),((first[10]<<1)|(first[11]>>7)),((first[11]<<1)|(first[12]>>7)),((first[12]<<1)|(first[13]>>7)),((first[13]<<1)|(first[14]>>7)),((first[14]<<1)|(first[15]>>7)),((first[15]<<1)|(first[16]>>7)),((first[16]<<1)|(first[17]>>7)),((first[17]<<1)|(first[18]>>7)),((first[18]<<1)|(first[19]>>7)),((first[19]<<1)|(first[20]>>7)),((first[20]<<1)|(first[21]>>7)),((first[21]<<1)|(first[22]>>7)),((first[22]<<1)|(first[23]>>7)),((first[23]<<1)|(first[24]>>7)),((first[24]<<1)|(first[25]>>7)),((first[25]<<1)|(first[26]>>7)),((first[26]<<1)|(first[27]>>7)),((first[27]<<1)|(first[28]>>7)),((first[28]<<1)|(first[29]>>7)),((first[29]<<1)|(first[30]>>7)),((first[30]<<1)|(first[31]>>7)),((first[31]<<1)|(first[32]>>7)),((first[32]<<1)|(first[33]>>7)),((first[33]<<1)|(first[34]>>7)),((first[34]<<1)|(first[35]>>7)),((first[35]<<1)|(first[36]>>7)),((first[36]<<1)|(first[37]>>7)),((first[37]<<1)|(first[38]>>7)),((first[38]<<1)|(first[39]>>7)),((first[39]<<1)|(first[40]>>7)),((first[40]<<1)|(first[41]>>7)),((first[41]<<1)|(first[42]>>7)),((first[42]<<1)|(first[43]>>7)),((first[43]<<1)|(first[44]>>7)),((first[44]<<1)|(first[45]>>7)),((first[45]<<1)|(first[46]>>7)),((first[46]<<1)|(first[47]>>7)),((first[47]<<1)|(first[48]>>7)),((first[48]<<1)|(first[49]>>7)),((first[49]<<1)|(first[50]>>7)),((first[50]<<1)|(first[51]>>7)),((first[51]<<1)|(first[52]>>7)),((first[52]<<1)|(first[53]>>7)),((first[53]<<1)|(first[54]>>7)),((first[54]<<1)|(first[55]>>7)),((first[55]<<1)|(first[56]>>7)),((first[56]<<1)|(first[57]>>7)),((first[57]<<1)|(first[58]>>7)),((first[58]<<1)|(first[59]>>7)),((first[59]<<1)|(first[60]>>7)),((first[60]<<1)|(first[61]>>7)),((first[61]<<1)|(first[62]>>7)),((first[62]<<1)|(first[63]>>7)),((first[63]<<1)|(second[0]>>7)),((second[0]<<1)|(second[1]>>7))])
}

@verified
@constant_time
fn _p521_nonzero(list<int> value) int {
   mut acc=0
   mut i=0
   while i<33 { acc=acc|value[i] i+=1 }
   def nz=acc|(0-acc)
   (nz>>63)&1
}

@verified
@constant_time
fn _p521_nonce_rfc6979(list<int> private_scalar,list<int> digest_raw) list<int> {
   def zero=_p521_zeros64()
   mut ones=_p521_ones64()
   def order=_p521_order_modulus()
   def reduced=_p521_select(_p521_sub(digest_raw,order,order),digest_raw,_p521_lt(digest_raw,order))
   mut bx=_p521_to_bytes(private_scalar)
   mut bh=_p521_to_bytes(reduced)
   mut k=zero
   mut v=ones
   mut init_message=_p521_rfc6979_init(v,0,bx,bh)
   mut next_k=_p521_hmac(k,init_message)
   _=_p521_zeroize(k)
   k=next_k
   mut next_v=_p521_hmac(k,v)
   _=_p521_zeroize(v)
   v=next_v
   _=_p521_zeroize(init_message)
   init_message=_p521_rfc6979_init(v,1,bx,bh)
   next_k=_p521_hmac(k,init_message)
   _=_p521_zeroize(k) _=_p521_zeroize(init_message)
   k=next_k
   next_v=_p521_hmac(k,v)
   _=_p521_zeroize(v)
   v=next_v
   mut chosen=0
   mut list<int> selected=[0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0]
   mut round=0
   while round<2 {
      next_v=_p521_hmac(k,v)
      _=_p521_zeroize(v)
      v=next_v
      mut list<int> first_v=[v[0],v[1],v[2],v[3],v[4],v[5],v[6],v[7],v[8],v[9],v[10],v[11],v[12],v[13],v[14],v[15],v[16],v[17],v[18],v[19],v[20],v[21],v[22],v[23],v[24],v[25],v[26],v[27],v[28],v[29],v[30],v[31],v[32],v[33],v[34],v[35],v[36],v[37],v[38],v[39],v[40],v[41],v[42],v[43],v[44],v[45],v[46],v[47],v[48],v[49],v[50],v[51],v[52],v[53],v[54],v[55],v[56],v[57],v[58],v[59],v[60],v[61],v[62],v[63]]
      next_v=_p521_hmac(k,v)
      _=_p521_zeroize(v)
      v=next_v
      mut candidate=_p521_nonce_candidate(first_v,v)
      _=_p521_zeroize(first_v)
      def nonzero=_p521_nonzero(candidate)
      def valid=nonzero&_p521_lt(candidate,order)
      def take=valid&(1-chosen)
      selected=_p521_select(selected,candidate,take)
      chosen=chosen|valid
      _=_p521_zeroize(candidate)
      mut reject_message=_p521_rfc6979_reject(v)
      next_k=_p521_hmac(k,reject_message)
      _=_p521_zeroize(k) _=_p521_zeroize(reject_message)
      k=next_k
      next_v=_p521_hmac(k,v)
      _=_p521_zeroize(v)
      v=next_v
      round+=1
   }
   _=_p521_zeroize(bx) _=_p521_zeroize(bh)
   _=_p521_zeroize(k) _=_p521_zeroize(v) _=_p521_zeroize(init_message)
   selected
}

@verified
@verified
@constant_time
fn _p521_scalar_mul_bytes_ct(list<int> a,list<int> b) list<int> {
   _p521_to_bytes(_p521_mul_mod_order(_p521_from_bytes_fixed(a),_p521_from_bytes_fixed(b),_p521_order_modulus()))
}

@verified
@constant_time
fn _p521_scalar_add_bytes_ct(list<int> a,list<int> b) list<int> {
   _p521_to_bytes(_p521_add(_p521_from_bytes_fixed(a),_p521_from_bytes_fixed(b),_p521_order_modulus()))
}

@verified
@constant_time
fn _p521_scalar_inverse_bytes_ct(list<int> value) list<int> {
   _p521_to_bytes(_p521_scalar_inverse_fixed(_p521_from_bytes_fixed(value)))
}

@constant_time
fn _p521_sign_scalar_digest_fixed(list<int> raw_scalar,list<int> digest_bytes) list<int> {
   if raw_scalar.len!=66 || digest_bytes.len!=64 { return [] }
   mut d=_p521_from_bytes_fixed(raw_scalar)
   def order=_p521_order_modulus()
   def digest_raw=_p521_from_bytes_fixed(digest_bytes)
   def digest=_p521_select(_p521_sub(digest_raw,order,order),digest_raw,_p521_lt(digest_raw,order))
   mut nonce=_p521_nonce_rfc6979(d,digest_raw)
   mut point=_p521_scalar_mult(nonce,_p521_base_point())
   mut affine=_p521_point_to_sec1(point)
   mut list<int> xb=[affine[1],affine[2],affine[3],affine[4],affine[5],affine[6],affine[7],affine[8],affine[9],affine[10],affine[11],affine[12],affine[13],affine[14],affine[15],affine[16],affine[17],affine[18],affine[19],affine[20],affine[21],affine[22],affine[23],affine[24],affine[25],affine[26],affine[27],affine[28],affine[29],affine[30],affine[31],affine[32],affine[33],affine[34],affine[35],affine[36],affine[37],affine[38],affine[39],affine[40],affine[41],affine[42],affine[43],affine[44],affine[45],affine[46],affine[47],affine[48],affine[49],affine[50],affine[51],affine[52],affine[53],affine[54],affine[55],affine[56],affine[57],affine[58],affine[59],affine[60],affine[61],affine[62],affine[63],affine[64],affine[65],affine[66]]
   mut x=_p521_from_bytes_fixed(xb)
   mut r=_p521_select(_p521_sub(x,order,order),x,_p521_lt(x,order))
   mut nonce_bytes=_p521_to_bytes(nonce)
   mut rb=_p521_to_bytes(r)
   mut list<int> digest_padded=[0,0,digest_bytes[0],digest_bytes[1],digest_bytes[2],digest_bytes[3],digest_bytes[4],digest_bytes[5],digest_bytes[6],digest_bytes[7],digest_bytes[8],digest_bytes[9],digest_bytes[10],digest_bytes[11],digest_bytes[12],digest_bytes[13],digest_bytes[14],digest_bytes[15],digest_bytes[16],digest_bytes[17],digest_bytes[18],digest_bytes[19],digest_bytes[20],digest_bytes[21],digest_bytes[22],digest_bytes[23],digest_bytes[24],digest_bytes[25],digest_bytes[26],digest_bytes[27],digest_bytes[28],digest_bytes[29],digest_bytes[30],digest_bytes[31],digest_bytes[32],digest_bytes[33],digest_bytes[34],digest_bytes[35],digest_bytes[36],digest_bytes[37],digest_bytes[38],digest_bytes[39],digest_bytes[40],digest_bytes[41],digest_bytes[42],digest_bytes[43],digest_bytes[44],digest_bytes[45],digest_bytes[46],digest_bytes[47],digest_bytes[48],digest_bytes[49],digest_bytes[50],digest_bytes[51],digest_bytes[52],digest_bytes[53],digest_bytes[54],digest_bytes[55],digest_bytes[56],digest_bytes[57],digest_bytes[58],digest_bytes[59],digest_bytes[60],digest_bytes[61],digest_bytes[62],digest_bytes[63]]
   mut kinv=_p521_scalar_inverse_bytes_ct(nonce_bytes)
   mut rd=_p521_scalar_mul_bytes_ct(rb,raw_scalar)
   mut sum=_p521_scalar_add_bytes_ct(digest_padded,rd)
   mut sb=_p521_scalar_mul_bytes_ct(kinv,sum)
   def valid=_p521_nonzero(nonce)&_p521_nonzero(r)&_p521_nonzero(_p521_from_bytes_fixed(sb))
   mut list<int> packed=[valid,rb[0],rb[1],rb[2],rb[3],rb[4],rb[5],rb[6],rb[7],rb[8],rb[9],rb[10],rb[11],rb[12],rb[13],rb[14],rb[15],rb[16],rb[17],rb[18],rb[19],rb[20],rb[21],rb[22],rb[23],rb[24],rb[25],rb[26],rb[27],rb[28],rb[29],rb[30],rb[31],rb[32],rb[33],rb[34],rb[35],rb[36],rb[37],rb[38],rb[39],rb[40],rb[41],rb[42],rb[43],rb[44],rb[45],rb[46],rb[47],rb[48],rb[49],rb[50],rb[51],rb[52],rb[53],rb[54],rb[55],rb[56],rb[57],rb[58],rb[59],rb[60],rb[61],rb[62],rb[63],rb[64],rb[65],sb[0],sb[1],sb[2],sb[3],sb[4],sb[5],sb[6],sb[7],sb[8],sb[9],sb[10],sb[11],sb[12],sb[13],sb[14],sb[15],sb[16],sb[17],sb[18],sb[19],sb[20],sb[21],sb[22],sb[23],sb[24],sb[25],sb[26],sb[27],sb[28],sb[29],sb[30],sb[31],sb[32],sb[33],sb[34],sb[35],sb[36],sb[37],sb[38],sb[39],sb[40],sb[41],sb[42],sb[43],sb[44],sb[45],sb[46],sb[47],sb[48],sb[49],sb[50],sb[51],sb[52],sb[53],sb[54],sb[55],sb[56],sb[57],sb[58],sb[59],sb[60],sb[61],sb[62],sb[63],sb[64],sb[65]]
   _=_p521_zeroize(d) _=_p521_zeroize(digest_raw) _=_p521_zeroize(digest)
   _=_p521_zeroize(nonce) _=_p521_zeroize(affine) _=_p521_zeroize(xb)
   _=_p521_zeroize(x) _=_p521_zeroize(r) _=_p521_zeroize(kinv) _=_p521_zeroize(nonce_bytes) _=_p521_zeroize(digest_padded)
   _=_p521_zeroize(rd) _=_p521_zeroize(sum)
   _=_p521_zeroize(rb) _=_p521_zeroize(sb)
   mut pi=0
   while pi<point.len { _=_p521_zeroize(point[pi]) pi+=1 }
   point=[]
   packed
}

fn p521_ecdsa_sign_sha512(any raw_scalar,any message) dict {
   if !is_list(raw_scalar) || raw_scalar.len!=66 { return {"ok":false,"signature":[]} }
   mut d=_p521_from_bytes(raw_scalar)
   def order=_p521_order_modulus()
   if d.len!=33 || _p521_lt(d,order)!=1 || _p521_nonzero(d)==0 {
      _=_p521_zeroize(d)
      return {"ok":false,"signature":[]}
   }
   def msg=is_str(message)?str_to_bytes(message):message
   if !is_list(msg) { _=_p521_zeroize(d) return {"ok":false,"signature":[]} }
   def digest_bytes=sha512_bytes(msg)
   if digest_bytes.len!=64 { _=_p521_zeroize(d) return {"ok":false,"signature":[]} }
   def packed=_p521_sign_scalar_digest_fixed(raw_scalar,digest_bytes)
   _=_p521_zeroize(d)
   if packed.len!=133 { return {"ok":false,"signature":[]} }
   mut signature=zero_list(132)
   mut i=0
   while i<132 { signature[i]=int(packed[i+1])&255 i+=1 }
   {"ok":int(packed[0])==1,"signature":signature}
}
