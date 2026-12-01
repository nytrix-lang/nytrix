;; Keywords: dct idct dct-iv dct32 dct9 mdct transform
;; Discrete cosine transforms. `dct4` is an FFT-based DCT-IV of any power-of-two
;; size; `dct9`, `idct3`, and `dct32_strided` are the fixed-size kernels used by
;; the MPEG audio hybrid filterbank. Buffers are f64 tbufs (core.tbuf).
module core.math.transform.dct(dct4_plan, dct4, dct9, idct3, dct32_strided)
use core
use core.tbuf
use core.math (sin, cos)
use core.math.transform.fft as fft

def f64 _PI = 3.14159265358979323846

fn _fr(any p, int i) float { f64buf_load(int(p),i) }

fn _fw(any p, int i, float v) { f64buf_store(int(p),i,v) }

def list<f64> _sec = [10.19000816, 0.50060302, 0.50241929, 3.40760851, 0.50547093, 0.52249861, 2.05778098, 0.51544732, 0.56694406, 1.48416460, 0.53104258, 0.64682180, 1.16943991, 0.55310392, 0.78815460, 0.97256821, 0.58293498, 1.06067765, 0.83934963, 0.62250412, 1.72244716, 0.74453628, 0.67480832, 5.10114861]

fn dct4_plan(int m) any {
   "Plan for an m-point DCT-IV (m a power of two, m >= 4)."
   def h = m / 2
   def t1c = f64buf_new(h)
   def t1s = f64buf_new(h)
   def t2c = f64buf_new(h)
   def t2s = f64buf_new(h)
   mut j = 0
   while j < h {
      def a = -_PI * float(j) / float(m)
      f64buf_store(t1c, j, cos(a))
      f64buf_store(t1s, j, sin(a))
      def b = -_PI * (float(j) + 0.25) / float(m)
      f64buf_store(t2c, j, cos(b))
      f64buf_store(t2s, j, sin(b))
      j += 1
   }
   def plan = i64buf_new(16)
   i64buf_store(plan, 0, m)
   i64buf_store(plan, 1, int(fft.fft_plan(h)))
   i64buf_store(plan, 2, int(t1c))
   i64buf_store(plan, 3, int(t1s))
   i64buf_store(plan, 4, int(t2c))
   i64buf_store(plan, 5, int(t2s))
   i64buf_store(plan, 6, int(f64buf_new(h + 8)))
   i64buf_store(plan, 7, int(f64buf_new(h + 8)))
   plan
}

@inline
fn _fr_i(int p, int i) f64 { load64_f64(p, i * 8) }

@inline
fn _fw_i(int p, int i, f64 v) { store64_f64(p, v, i * 8) }

fn dct4(any plan, any x, any u) {
   "DCT-IV: u[n] = sum_k x[k] cos(pi/m (n + 1/2)(k + 1/2)). x and u may not alias."
   def int pq = int(plan)
   def int m = load64_i(pq, 0)
   def int h = m >> 1
   def int fp = load64_i(pq, 8)
   def pow2 = fft.fft_is_pow2(fp)
   def int rev = pow2 ? int(fft.fft_rev(fp)) : 0
   def int t1c = load64_i(pq, 16)
   def int t1s = load64_i(pq, 24)
   def int t2c = load64_i(pq, 32)
   def int t2s = load64_i(pq, 40)
   def int bre = load64_i(pq, 48)
   def int bim = load64_i(pq, 56)
   def int px = int(x)
   def int pu = int(u)
   mut int j = 0
   while j < h {
      def f64 a = _fr_i(px, j << 1)
      def f64 b = _fr_i(px, m - 1 - (j << 1))
      def f64 c = _fr_i(t1c, j)
      def f64 s = _fr_i(t1s, j)
      def int p = pow2 ? load64_i(rev, j * 8) : j
      _fw_i(bre, p, a * c - b * s)
      _fw_i(bim, p, a * s + b * c)
      j += 1
   }
   if pow2 { fft.fft_butterflies(fp, bre, bim) } else { fft.fft(fp, bre, bim) }
   j = 0
   while j < h {
      def f64 c = _fr_i(t2c, j)
      def f64 s = _fr_i(t2s, j)
      def f64 vr = _fr_i(bre, j)
      def f64 vi = _fr_i(bim, j)
      _fw_i(pu, j << 1, vr * c - vi * s)
      _fw_i(pu, m - 1 - (j << 1), -(vr * s + vi * c))
      j += 1
   }
}

fn dct9(any y, int p) {
   mut s0 = _fr(y,p)
   mut s2 = _fr(y,p+2)
   mut s4 = _fr(y,p+4)
   mut s6 = _fr(y,p+6)
   mut s8 = _fr(y,p+8)
   mut t0 = s0+s6*0.5
   s0 -= s6
   mut t4 = (s4+s2)*0.93969262
   mut t2 = (s8+s2)*0.76604444
   s6 = (s4-s8)*0.17364818
   s4 += s8-s2
   s2 = s0-s4*0.5
   _fw(y,p+4,s4+s0)
   s8 = t0-t2+s6
   s0 = t0-t4+t2
   s4 = t0+t4-s6
   mut s1 = _fr(y,p+1)
   mut s3 = _fr(y,p+3)
   mut s5 = _fr(y,p+5)
   mut s7 = _fr(y,p+7)
   s3 *= 0.86602540
   t0 = (s5+s1)*0.98480775
   t4 = (s5-s7)*0.34202014
   t2 = (s1+s7)*0.64278761
   s1 = (s1-s5-s7)*0.86602540
   s5 = t0-s3-t2
   s7 = t4-s3-t0
   s3 = t4+s3-t2
   _fw(y,p,s4-s7)
   _fw(y,p+1,s2+s1)
   _fw(y,p+2,s0-s3)
   _fw(y,p+3,s8+s5)
   _fw(y,p+5,s8-s5)
   _fw(y,p+6,s0+s3)
   _fw(y,p+7,s2-s1)
   _fw(y,p+8,s4+s7)
}

fn idct3(float x0, float x1, float x2, any scratch, int p) {
   def m = x1*0.86602540
   def a = x0-x2*0.5
   _fw(scratch,p+1,x0+x2)
   _fw(scratch,p,a+m)
   _fw(scratch,p+2,a-m)
}

fn dct32_strided(any g, int base, int n, any s) {
   mut k = 0
   while k < n {
      mut i = 0
      while i < 8 {
         def x0 = _fr(g,base+k+i*18)
         def x1 = _fr(g,base+k+(15-i)*18)
         def x2 = _fr(g,base+k+(16+i)*18)
         def x3 = _fr(g,base+k+(31-i)*18)
         def a = x0+x3
         def b = x1+x2
         def c = (x1-x2)*float(_sec[3*i])
         def d = (x0-x3)*float(_sec[3*i+1])
         _fw(s,i,a+b)
         _fw(s,8+i,(a-b)*float(_sec[3*i+2]))
         _fw(s,16+i,d+c)
         _fw(s,24+i,(d-c)*float(_sec[3*i+2]))
         i += 1
      }
      i = 0
      while i < 4 {
         def p = i*8
         mut x0 = _fr(s,p)
         mut x1 = _fr(s,p+1)
         mut x2 = _fr(s,p+2)
         mut x3 = _fr(s,p+3)
         mut x4 = _fr(s,p+4)
         mut x5 = _fr(s,p+5)
         mut x6 = _fr(s,p+6)
         mut x7 = _fr(s,p+7)
         mut xt = x0-x7
         x0 += x7
         x7 = x1-x6
         x1 += x6
         x6 = x2-x5
         x2 += x5
         x5 = x3-x4
         x3 += x4
         x4 = x0-x3
         x0 += x3
         x3 = x1-x2
         x1 += x2
         _fw(s,p,x0+x1)
         _fw(s,p+4,(x0-x1)*0.70710677)
         x5 += x6
         x6 = (x6+x7)*0.70710677
         x7 += xt
         x3 = (x3+x4)*0.70710677
         x5 -= x7*0.198912367
         x7 += x5*0.382683432
         x5 -= x7*0.198912367
         x0 = xt-x6
         xt += x6
         _fw(s,p+1,(xt+x7)*0.50979561)
         _fw(s,p+2,(x4+x3)*0.54119611)
         _fw(s,p+3,(x0-x5)*0.60134488)
         _fw(s,p+5,(x0+x5)*0.89997619)
         _fw(s,p+6,(x4-x3)*1.30656302)
         _fw(s,p+7,(xt-x7)*2.56291556)
         i += 1
      }
      i = 0
      while i < 7 {
         _fw(g,base+k+4*i*18,_fr(s,i))
         _fw(g,base+k+(4*i+1)*18,_fr(s,16+i)+_fr(s,24+i)+_fr(s,25+i))
         _fw(g,base+k+(4*i+2)*18,_fr(s,8+i)+_fr(s,9+i))
         _fw(g,base+k+(4*i+3)*18,_fr(s,17+i)+_fr(s,24+i)+_fr(s,25+i))
         i += 1
      }
      _fw(g,base+k+28*18,_fr(s,7))
      _fw(g,base+k+29*18,_fr(s,23)+_fr(s,31))
      _fw(g,base+k+30*18,_fr(s,15))
      _fw(g,base+k+31*18,_fr(s,31))
      k += 1
   }
}
