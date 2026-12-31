;; Double-double complex-plane navigation and reference arithmetic. A number
;; is [hi,lo], the unevaluated sum of two non-overlapping binary64 words.
module core.os.render.viewer.graphics.sets.precision(add,sub,mul,scale,view,point,shift,pan,precision_floor,clamp_view,zoom_target,advance_view,choose_deep,escape_sample)
use core
use core.math (abs,max,clamp,log,exp)
use core.math.float (is_nan,is_inf)

fn _valid(f64 v) bool { !is_nan(v) && !is_inf(v) }

fn _sum(f64 a,f64 b) list {
   def f64 s=a+b
   def f64 v=s-a
   [s,(a-(s-v))+(b-v)]
}

fn add(list a,list b) list {
   def list s=_sum(float(a[0]),float(b[0]))
   _sum(float(s[0]),float(s[1])+float(a[1])+float(b[1]))
}

fn _neg(list a) list { [-float(a[0]),-float(a[1])] }

fn sub(list a,list b) list { add(a,_neg(b)) }

fn _product(f64 a,f64 b) list {
   ;; Dekker's product, using binary64 operations without a fused multiply
   ;; requirement. All fractal arithmetic is bounded by the escape radius.
   def f64 p=a*b
   def f64 ca=134217729.0*a,cb=134217729.0*b
   def f64 ah=ca-(ca-a),bh=cb-(cb-b)
   def f64 al=a-ah,bl=b-bh
   [p,((ah*bh-p)+ah*bl+al*bh)+al*bl]
}

fn mul(list a,list b) list {
   def f64 ah=float(a[0]),al=float(a[1]),bh=float(b[0]),bl=float(b[1])
   def list p=_product(ah,bh)
   _sum(float(p[0]),float(p[1])+ah*bl+al*bh+al*bl)
}

fn scale(list a,f64 b) list { mul(a,[b,0.0]) }

fn _abs(list a) list {
   def f64 hi=float(a[0]),lo=float(a[1])
   hi<0.0 || (hi==0.0 && lo<0.0) ? _neg(a) : a
}

fn _equal(list a,list b) bool {
   float(a[0])==float(b[0]) && float(a[1])==float(b[1])
}

fn _le(list a,f64 b) bool {
   def f64 hi=float(a[0])
   hi<b || (hi==b && float(a[1])<=0.0)
}

;; View retains the original x,y,span prefix. The final two fields carry
;; the sub-ULP center residuals. Span only needs relative binary64 precision.
fn view(list v) list {
   def list x=_sum(float(v[0]),float(v.get(3,0.0)))
   def list y=_sum(float(v[1]),float(v.get(4,0.0)))
   [float(x[0]),float(y[0]),float(v[2]),float(x[1]),float(y[1])]
}

fn _x(list v) list { [float(v[0]),float(v.get(3,0.0))] }

fn _y(list v) list { [float(v[1]),float(v.get(4,0.0))] }

fn _with(list x,list y,f64 span) list { [float(x[0]),float(y[0]),span,float(x[1]),float(y[1])] }

fn point(list v,f64 w,f64 h,f64 x,f64 y) list {
   "Return [real hi, imaginary hi, real lo, imaginary lo] at a framebuffer point."
   def list unit=scale([float(v[2]),0.0],1.0/max(1.0,h))
   def list px=add(_x(v),scale(unit,x-w*0.5))
   def list py=add(_y(v),scale(unit,y-h*0.5))
   [float(px[0]),float(py[0]),float(px[1]),float(py[1])]
}

fn shift(list v,f64 dx,f64 dy) list {
   _with(add(_x(v),[dx,0.0]),add(_y(v),[dy,0.0]),float(v[2]))
}

fn pan(list v,f64 h,f64 dx,f64 dy) list {
   def list unit=scale([float(v[2]),0.0],1.0/max(1.0,h))
   _with(add(_x(v),scale(unit,-dx)),add(_y(v),scale(unit,-dy)),float(v[2]))
}

fn _magnitude(list v) f64 { max(1.0,max(abs(float(v[0])),abs(float(v[1])))) }

fn precision_floor(list v,f64 h,bool wide,bool deep) f64 {
   ;; About 98 bits of useful significand (headroom for orbit arithmetic);
   ;; binary64/binary32 fallbacks retain their original conservative floors.
   _magnitude(v)*max(1.0,h)*(deep ? 3.1554436208840472e-30 : (wide ? 8.881784197001252e-16 : 4.76837158203125e-7))
}

fn clamp_view(list v,f64 h,bool wide,bool deep) list {
   def f64 floor=precision_floor(v,h,wide,deep)
   if float(v[2])>=floor { return view(v) }
   _with(_x(v),_y(v),floor)
}

fn zoom_target(list v,f64 factor,f64 w,f64 h,f64 x,f64 y,bool wide,bool deep) list {
   if !_valid(factor) || factor<=0.0 || !_valid(x) || !_valid(y) || h<=0.0 { return view(v) }
   def f64 old=float(v[2])
   def f64 floor=precision_floor(v,h,wide,deep)
   mut f64 next=clamp(old*factor,floor,max(20.0,floor))
   mut list candidate=view(v)
   for i in range(3) {
      def list delta=scale(sub([old,0.0],[next,0.0]),1.0/h)
      candidate=_with(add(_x(v),scale(delta,x-w*0.5)),add(_y(v),scale(delta,y-h*0.5)),next)
      def f64 f=precision_floor(candidate,h,wide,deep)
      if next>=f { return candidate }
      next=f
   }
   clamp_view(candidate,h,wide,deep)
}

fn advance_view(list v,list target,f64 h,f64 dt) list {
   if !_valid(dt) || dt<=0.0 { return view(v) }
   def f64 old=float(v[2]),goal=float(target[2])
   def list dx=sub(_x(target),_x(v)),dy=sub(_y(target),_y(v))
   def f64 ratio=log(goal/old)
   if abs(ratio)<0.0001 && max(abs(float(dx[0])),abs(float(dy[0])))*max(1.0,h)/old<0.05 { return view(target) }
   def f64 t=1.0-exp(-24.0*clamp(dt,0.0,0.1))
   def f64 next=old*exp(ratio*t)
   def f64 blend=abs(ratio)<1e-8 ? t : clamp((next-old)/(goal-old),0.0,1.0)
   mut list nx=[]
   mut list ny=[]
   if blend<=0.5 {
      nx=add(_x(v),scale(dx,blend)) ny=add(_y(v),scale(dy,blend))
   } else {
      ;; Measure the smaller remaining distance directly. 1-blend rounds
      ;; to zero when a very large zoom approaches the target.
      def f64 rem=abs(ratio)<1e-8 ? 1.0-t : clamp((next-goal)/(old-goal),0.0,1.0)
      nx=sub(_x(target),scale(dx,rem)) ny=sub(_y(target),scale(dy,rem))
   }
   if _equal(nx,_x(v)) && _equal(ny,_y(v)) && next==old { return view(target) }
   _with(nx,ny,next)
}

fn choose_deep(list v,f64 h,bool was_deep,bool has64,bool has_deep) bool {
   if !has_deep { return false }
   if !has64 { return true }
   float(v[2])/max(1.0,h)<_magnitude(v)*(was_deep ? 8e-15 : 4e-15)
}

fn escape_sample(int formula,int mode,list x,list y,list jr,list ji,int limit) list {
   "Reference double-double recurrence matching the deep shader. All four formulas and Julia mode use both words."
   def list cx=mode==1 ? jr : x,cy=mode==1 ? ji : y
   mut list zr=mode==1 ? x : [0.0,0.0]
   mut list zi=mode==1 ? y : [0.0,0.0]
   mut list r2=add(mul(zr,zr),mul(zi,zi))
   mut list check_r=zr,check_i=zi
   mut int block=8,next=8,i=0
   while i<limit && _le(r2,256.0) {
      def list a=formula==2 ? _abs(zr) : zr
      def list b=formula==2 ? _abs(zi) : (formula==3 ? _neg(zi) : zi)
      def list aa=mul(a,a),bb=mul(b,b)
      if formula==1 {
         zr=add(mul(a,sub(aa,scale(bb,3.0))),cx)
         zi=add(mul(b,sub(scale(aa,3.0),bb)),cy)
      } else {
         zr=add(sub(aa,bb),cx)
         zi=add(scale(mul(a,b),2.0),cy)
      }
      i+=1
      r2=add(mul(zr,zr),mul(zi,zi))
      if !_le(r2,256.0) { break }
      if _equal(zr,check_r) && _equal(zi,check_i) { return [false,0.0,limit] }
      if i==next { check_r=zr check_i=zi block*=2 next+=block }
   }
   if _le(r2,256.0) { return [false,0.0,limit] }
   def f64 degree=formula==1 ? 3.0 : 2.0
   [true,max(0.0,float(i)+1.0-log(log(max(float(r2[0]),4.0))*0.5)/log(degree)),i]
}
