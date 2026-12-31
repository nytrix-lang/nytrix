;; Native geometry command model for the ImSpinner adaptation.
;; See ../spinner.ny for upstream MIT notice and pinned revision.
;; All coordinates are local logical pixels, +Y down. Families only generate
;; bounded, ordered commands; the GUI adapter owns layout and the renderer.
module core.os.render.viewer.interface.toolkit.spinners.paint(num,count,flag,ink,pack,fade,mix,hsv,rgb_hsv,mod,fract,lerp,ease,polar,rot,segments,dot,ring,arc,sector,line,rect,outline,poly,path,clip,unclip,measure,text,chars,emit,context)
use core
use core.math (sin,cos,sqrt,exp,pow,asin,floor,ceil,abs,min,max,clamp,fmod)
use core.str as str

def f64 PI=3.141592653589793
def f64 TAU=6.283185307179586

;; Hard bounds protect custom counts, extreme sizes and invalid caller data.
def int COMMAND_LIMIT=8192
def int POINT_LIMIT=1024

fn _finite(f64 x) bool { x>= -1000000.0 && x<=1000000.0 }

fn num(dict o,str key,f64 fallback) f64 {
   def any raw=o.get(key,fallback)
   if !is_int(raw) && !is_float(raw) { return fallback }
   def f64 value=float(raw)
   _finite(value) ? value : fallback
}

fn count(dict o,str key,int fallback,int lo=1,int hi=128) int {
   int(clamp(num(o,key,float(fallback)),float(lo),float(hi)))
}

fn flag(dict o,str key,bool fallback) bool {
   def any v=o.get(key,fallback)
   if is_bool(v) || is_int(v) { return bool(v) }
   fallback
}

fn _byte(f64 x) int { int(clamp(x,0.0,1.0)*255.0+0.5) }

fn pack(f64 r,f64 g,f64 b,f64 a=1.0) int {
   _byte(r)|(_byte(g)<<8)|(_byte(b)<<16)|(_byte(a)<<24)
}

fn ink(dict o,str key,int fallback) int {
   def any v=o.get(key,fallback)
   if is_int(v) { return int(v)&0xffffffff }
   if is_list(v) && v.len>=3 {
      return pack(float(v[0]),float(v[1]),float(v[2]),float(v.get(3,1.0)))
   }
   fallback
}

fn fade(int color,f64 alpha) int {
   def f64 a=float((color>>24)&255)*clamp(alpha,0.0,1.0)
   (color&0xffffff)|(int(a+0.5)<<24)
}

fn lerp(f64 a,f64 b,f64 t) f64 { a+(b-a)*t }

fn mix(int a,int b,f64 t) int {
   def f64 f=clamp(t,0.0,1.0)
   mut int v=0
   for i in range(4) {
      def int shift=i*8
      def f64 av=float((a>>shift)&255),bv=float((b>>shift)&255)
      v=v|(int(av+(bv-av)*f+0.5)<<shift)
   }
   v
}

fn mod(f64 x,f64 period) f64 {
   if !_finite(x) || period<=0.0000001 || !_finite(period) { return 0.0 }
   def f64 p=fmod(x,period)
   p<0.0 ? p+period : p
}

fn fract(f64 x) f64 { mod(x,1.0) }

fn hsv(f64 hue,f64 sat,f64 val,f64 alpha=1.0) int {
   def f64 h=fract(hue)*6.0,s=clamp(sat,0.0,1.0),v=clamp(val,0.0,1.0)
   def int i=int(floor(h))
   def f64 f=h-float(i),p=v*(1.0-s),q=v*(1.0-f*s),t=v*(1.0-(1.0-f)*s)
   match i%6 {
      0 -> pack(v,t,p,alpha)
      1 -> pack(q,v,p,alpha)
      2 -> pack(p,v,t,alpha)
      3 -> pack(p,q,v,alpha)
      4 -> pack(t,p,v,alpha)
      _ -> pack(v,p,q,alpha)
   }
}

fn rgb_hsv(int color) list {
   def f64 r=float(color&255)/255.0,g=float((color>>8)&255)/255.0,b=float((color>>16)&255)/255.0
   def f64 v=max(r,max(g,b)),lo=min(r,min(g,b)),d=v-lo
   mut f64 h=0.0
   if d>0.0000001 {
      if v==r { h=(g-b)/d }
      elif v==g { h=(b-r)/d+2.0 }
      else { h=(r-g)/d+4.0 }
   }
   [fract(h/6.0),v>0.0 ? d/v : 0.0,v,float((color>>24)&255)/255.0]
}

fn polar(f64 radius,f64 angle,f64 x=0.0,f64 y=0.0) list { [x+radius*cos(angle),y+radius*sin(angle)] }

fn rot(list p,f64 angle) list {
   def f64 x=float(p[0]),y=float(p[1]),co=cos(angle),si=sin(angle)
   [x*co-y*si,x*si+y*co]
}

fn segments(f64 radius) int {
   ;; Conservative chord error at the nominal logical scale; renderer
   ;; increases arc tessellation with physical DPI when necessary.
   int(clamp(float(ceil(TAU*sqrt(max(1.0,radius)/2.0))),12.0,128.0))
}

fn _quad(f64 t) f64 { t<0.5 ? 2.0*t*t : -1.0+(4.0-2.0*t)*t }

fn _expo(f64 t) f64 {
   if t==0.0 || t==1.0 { return t }
   t<0.5 ? 0.5*pow(2.0,20.0*t-10.0) : 0.5*(2.0-pow(2.0,-20.0*t+10.0))
}

fn _elastic(f64 t,f64 amplitude,f64 period) f64 {
   if t==0.0 || t==1.0 { return t }
   def f64 p=max(0.00001,abs(period)),a=max(1.0,amplitude)
   def f64 s=amplitude<1.0 ? p/4.0 : p/TAU*asin(1.0/a)
   def f64 u=2.0*t
   if u<1.0 { return -0.5*a*pow(2.0,10.0*(u-1.0))*sin((u-1.0-s)*TAU/p) }
   a*pow(2.0,-10.0*(u-1.0))*sin((u-1.0-s)*TAU/p)*0.5+1.0
}

fn ease(int mode,list params) f64 {
   ;; Upstream e_ease_* modes 0..8, with bounded inputs and the same
   ;; equations. Gravity's 0.01s integration is evaluated analytically.
   def f64 a=float(params.get(0,0.0)),b=float(params.get(1,PI)),c=float(params.get(2,1.0)),d=float(params.get(3,0.0))
   if mode==1 { return _quad(max(sin(a)-0.5,0.0)*(b*0.5)) }
   if mode==2 { return _expo(max(sin(a)-0.5,0.0)*(b*0.4))*(b*0.3) }
   if mode==3 {
      def f64 t=sin(mod(a,max(0.00001,abs(b))))
      return exp(-0.5*t)*cos(sqrt(10.0)*sqrt(0.75)*t)*c+d
   }
   if mode==4 {
      if a<0.0 { return 1.0 }
      def f64 t=float(ceil(a*100.0))*0.01
      return max(0.0,1.0-0.5*9.81*t*t/10.0)
   }
   if mode==5 { return b*sin(a)*cos(a)/(1.0+sin(a)*sin(a)) }
   if mode==6 { return _elastic(b,c,d) }
   if mode==7 { return 0.5*(1.0-cos(a*PI)) }
   if mode==8 { def f64 t=mod(a,25.0) return 6.28*exp(-0.09*t)*cos(sqrt(2.1/5.0)*t) }
   0.0
}

fn context(f64 radius,f64 seconds,int color=0xffffffff,int bg=0x80ffffff,int alt=0xff0000ff,f64 font_size=13.0,dict metrics=dict(0)) dict {
   {"radius":clamp(radius,1.0,256.0),"time":_finite(seconds) ? seconds : 0.0,"color":color,"bg":bg,"alt":alt,"font_size":clamp(font_size,1.0,96.0),"metrics":metrics,"commands":[],"clip_depth":0,"truncated":false}
}

@noinline
@effects(all)
fn emit(dict c,list cmd) {
   def list items=c.get("commands",[])
   if items.len>=COMMAND_LIMIT { c["truncated"]=true return }
   c["commands"]=items.append(cmd)
}

fn _pos(f64 x,f64 y) bool { _finite(x) && _finite(y) }

fn _points(list points) bool {
   if points.len<2 || points.len>POINT_LIMIT { return false }
   for raw in points {
      if !is_list(raw) || raw.len<2 { return false }
      if !_pos(float(raw[0]),float(raw[1])) { return false }
   }
   true
}

@noinline
@effects(all)
fn dot(dict c,f64 x,f64 y,f64 radius,int color) {
   if _pos(x,y) && radius>0.0 && _finite(radius) && ((color>>24)&255)!=0 { emit(c,["dot",x,y,radius,color]) }
}

@noinline
@effects(all)
fn ring(dict c,f64 x,f64 y,f64 radius,f64 width,int color) { arc(c,x,y,radius,0.0,TAU,width,color) }

@noinline
@effects(all)
fn arc(dict c,f64 x,f64 y,f64 radius,f64 start,f64 end,f64 width,int color) {
   if !_pos(x,y) || !_finite(radius) || !_finite(start) || !_finite(end) || !_finite(width) || radius<=0.0 || width<=0.0 || abs(end-start)<=0.000001 || ((color>>24)&255)==0 { return }
   def f64 sweep=clamp(end-start,-TAU*8.0,TAU*8.0),a=mod(start,TAU)
   emit(c,["arc",x,y,radius,a,a+sweep,width,color])
}

@noinline
@effects(all)
fn sector(dict c,f64 x,f64 y,f64 radius,f64 start,f64 end,int color) {
   if !_pos(x,y) || !_finite(radius) || !_finite(start) || !_finite(end) || radius<=0.0 || abs(end-start)<=0.000001 || ((color>>24)&255)==0 { return }
   def f64 a=mod(start,TAU)
   emit(c,["sector",x,y,radius,a,a+clamp(end-start,-TAU,TAU),color])
}

@noinline
@effects(all)
fn line(dict c,f64 x1,f64 y1,f64 x2,f64 y2,f64 width,int color) {
   if _pos(x1,y1) && _pos(x2,y2) && _finite(width) && width>0.0 && ((color>>24)&255)!=0 { emit(c,["line",x1,y1,x2,y2,width,color]) }
}

@noinline
@effects(all)
fn rect(dict c,f64 x1,f64 y1,f64 x2,f64 y2,int color,f64 rounding=0.0) {
   if _pos(x1,y1) && _pos(x2,y2) && x1!=x2 && y1!=y2 && ((color>>24)&255)!=0 {
      emit(c,["rect",min(x1,x2),min(y1,y2),max(x1,x2),max(y1,y2),color,max(0.0,rounding)])
   }
}

@noinline
@effects(all)
fn outline(dict c,f64 x1,f64 y1,f64 x2,f64 y2,f64 width,int color,f64 rounding=0.0) {
   if _pos(x1,y1) && _pos(x2,y2) && x1!=x2 && y1!=y2 && width>0.0 && _finite(width) && ((color>>24)&255)!=0 {
      emit(c,["outline",min(x1,x2),min(y1,y2),max(x1,x2),max(y1,y2),width,color,max(0.0,rounding)])
   }
}

@noinline
@effects(all)
fn poly(dict c,list points,int color) {
   if points.len>=3 && _points(points) && ((color>>24)&255)!=0 { emit(c,["poly",points,color]) }
}

@noinline
@effects(all)
fn path(dict c,list points,f64 width,int color,bool closed=false) {
   if _points(points) && width>0.0 && _finite(width) && ((color>>24)&255)!=0 { emit(c,["path",points,width,color,closed]) }
}

@noinline
@effects(all)
fn clip(dict c,list r) {
   if r.len!=4 || int(c.get("clip_depth",0))>=16 || c.get("truncated",false) { return }
   if !_pos(float(r[0]),float(r[1])) || !_pos(float(r[2]),float(r[3])) { return }
   emit(c,["clip",r])
   c["clip_depth"]=int(c.get("clip_depth",0))+1
}

@noinline
@effects(all)
fn unclip(dict c) {
   if int(c.get("clip_depth",0))<=0 { return }
   emit(c,["unclip"])
   c["clip_depth"]=int(c["clip_depth"])-1
}

fn chars(str s) list {
   ;; Split by Unicode scalar, not UTF-8 bytes. The cap bounds text effects.
   mut list out=[]
   mut int at=0
   while at<s.len && out.len<128 {
      def int b=load8(s,at)&255
      mut int n=b<128 ? 1 : (b>=194 && b<224 ? 2 : (b>=224 && b<240 ? 3 : (b>=240 && b<=244 ? 4 : 1)))
      if at+n>s.len { n=1 }
      def str ch=str.str_slice(s,at,at+n)
      if str.utf8_valid(ch) { out=out.append(ch) } else { out=out.append("?") }
      at+=n
   }
   out
}

fn measure(dict c,str value,f64 size) list {
   def dict metrics=c.get("metrics",{})
   mut f64 width=0.0
   for ch in chars(value) { width+=float(metrics.get(ch,0.60))*size }
   [width,size*float(c.get("line_ratio",1.0))]
}

@noinline
@effects(all)
fn text(dict c,f64 x,f64 y,str value,f64 size,int color,f64 rotation=0.0,f64 sx=1.0,f64 sy=1.0,list pivot=[],list perspective=[]) {
   if !_pos(x,y) || !_finite(size) || size<=0.0 || value.len==0 || !_finite(rotation) || !_finite(sx) || !_finite(sy) || ((color>>24)&255)==0 { return }
   ;; Clamp to valid UTF-8 and a bounded number of glyphs even for external text.
   def str bounded=str.join(chars(value),"")
   if bounded.len==0 { return }
   def list p=pivot.len==2 ? pivot : [x,y]
   emit(c,["text",x,y,bounded,size,color,rotation,sx,sy,p,perspective])
}
