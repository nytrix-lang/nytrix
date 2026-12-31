;; Native port of ImSpinner imspinner_dots.h, definitions 0..31.
;; Pinned upstream revision 8a4e32433f4bfde358db761aec345823c342121c.
;; Copyright (c) Dalerank and contributors, MIT; full license in spinner notice.
;; Coordinates are relative to the widget centre. Native paint owns clipping
;; and antialiasing. Explicit upstream lt segment counts become polygons.
module core.os.render.viewer.interface.toolkit.spinners.dotsa(render)
use core
use core.math (PI,cos,sin,abs,min,max,ceil,exp,sqrt,fmod)
use core.os.render.viewer.interface.toolkit.spinners.paint as sp

fn _r(dict c) f64 { max(0.0,float(c["radius"])) }

fn _th(dict o) f64 { max(0.0,sp.num(o,"thickness",2.0)) }

fn _phase(dict c,dict o,f64 speed=2.8) f64 { float(c["time"])*sp.num(o,"speed",speed) }

fn _mode(dict o) int { int(sp.num(o,"mode",0.0)) }

fn _lt(dict o) int { sp.count(o,"lt",8,0,128) }

fn _height(dict c) f64 { 2.0*(_r(c)+max(0.0,float(c.get("padding_y",0.0)))) }

fn _spacing(f64 r,f64 t,f64 k,f64 cap=128.0) f64 {
   min(cap,2.0*r/(max(t,0.01)*k))
}

fn _hue(list hsv,f64 delta) int {
   sp.hsv(sp.fract(float(hsv[0])+delta),float(hsv[1]),float(hsv[2]))
}

fn _spring(f64 t,f64 a=1.5707963267948966,f64 b=1.5707963267948966) f64 {
   ;; damped_spring(1,10,1,t,a,b)
   exp(-0.5*t)*cos(sqrt(10.0)*sqrt(0.75)*t)*a+b
}

fn _infinity(f64 t,f64 a) f64 {
   def f64 s=sin(t)
   a*s*cos(t)/(1.0+s*s)
}

fn _point(dict c,f64 x,f64 y,f64 r,int col,int segments=0) {
   if r<=0.0 { return }
   if segments<=0 { sp.dot(c,x,y,r,col) return }
   def int n=max(3,min(128,segments))
   mut list pts=[]
   for i in range(n) {
      def f64 a=2.0*PI*float(i)/float(n)
      pts=pts.append([x+r*cos(a),y+r*sin(a)])
   }
   sp.poly(c,pts,col)
}

fn _polar_dot(dict c,f64 r,f64 a,f64 t,int col,int segments=8) {
   _point(c,r*cos(a),r*sin(a),t,col,segments)
}

;; The three upstream accelerating rotations advance a velocity and a
;; virtual time once per draw. With caller-owned state, retain that exact
;; recurrence; the stateless preview replays at a nominal 60 Hz within a
;; bounded 30-second window, avoiding unbounded work for old timestamps.
fn _velocity_clock(str name,dict c,dict o,bool galaxy=false) f64 {
   def f64 speed=sp.num(o,"speed",2.8)
   def any saved=o.get("state",nil)
   mut f64 velocity=0.0,clock=0.0
   mut int frames=1
   if is_dict(saved) {
      def dict state=saved
      def any previous=state.get(name,{})
      if is_dict(previous) {
         def dict prior=previous
         velocity=sp.num(prior,"velocity",0.0)
         clock=sp.num(prior,"vtime",0.0)
      }
   } else {
      frames=1+int(sp.mod(max(0.0,float(c["time"])),30.0)*60.0)
   }
   for i in range(frames) {
      def f64 d=fmod(clock,PI)
      clock+=velocity*(galaxy ? speed : 1.0)
      def f64 rate=galaxy ? 1.0 : speed
      if d>0.0 && d<PI/2.0 { velocity+=0.001*rate }
      elif d>PI*0.9 && d<PI { velocity-=0.01*rate }
      velocity=max(0.01,min(0.1,velocity))
   }
   if is_dict(saved) {
      def dict state=saved
      state[name]={"velocity":velocity,"vtime":clock}
   }
   return clock
}

;; 0. SpinnerBounceDots
fn _bounce_dots(dict c,dict o) {
   def f64 r=_r(c),t=_th(o),start=_phase(c,o)
   def int n=sp.count(o,"dots",3),mode=_mode(o),col=int(c["color"])
   def f64 spacing=2.5*t,hsize=float(n-1)*spacing/2.0
   for i in range(n) {
      mut f64 a=start+PI-float(i)*PI/float(n)
      if mode==1 { a=_spring(sin(sp.mod(start+float(i)*PI/float(n*2),2.0*PI))) }
      elif mode==2 { a=_infinity(start+float(i)*PI/float(n*2),r) }
      _point(c,-hsize+float(i)*spacing,min(0.0,sin(a*0.8)*t*2.0),t,col,8)
   }
}

;; 1. SpinnerZipDots
fn _zip_dots(dict c,dict o) {
   def f64 t=_th(o),start=_phase(c,o)
   def int n=sp.count(o,"dots",5),col=int(c["color"])
   def f64 spacing=3.5*t,hsize=float(n-1)*spacing/2.0
   for i in range(n) {
      def f64 y=min(0.0,sin((start+PI-float(i)*PI/float(n))*0.8)*t*2.0)
      def f64 x=-hsize+float(i)*spacing
      _point(c,x,y,t,col,8)
      _point(c,x,y+2.0*abs(y),t,col,8)
   }
}

;; 2. SpinnerDotsToPoints
fn _dots_to_points(dict c,dict o) {
   ;; offset_k is present in the upstream signature but never used there.
   def f64 t=_th(o),start=sp.mod(_phase(c,o,1.8),2.0*PI)
   def int n=sp.count(o,"dots",5)
   def list hsv=sp.rgb_hsv(int(c["color"]))
   def f64 spacing=t*3.5,hsize=float(n-1)*spacing/2.0
   for i in range(n) {
      def f64 index=float(i)
      def int col=_hue(hsv,index*2.0/float(n))
      if start<PI/2.0 {
         _point(c,-hsize+max(sin(start)*index*spacing,0.0),0.0,t,col,8)
      } else {
         def f64 th=sin(max(start-PI*index/float(n),PI/2.0))*t
         _point(c,-hsize+index*spacing,0.0,th,col,8)
      }
   }
}

;; 3. SpinnerDotsToBar
fn _dots_to_bar(dict c,dict o) {
   def f64 r=_r(c),t=_th(o),start=_phase(c,o),k=sp.num(o,"offset_k",0.5)
   def int n=sp.count(o,"dots",5)
   def list hsv=sp.rgb_hsv(int(c["color"]))
   def f64 spacing=t*3.5,hsize=float(n-1)*spacing/2.0
   for i in range(n) {
      def f64 index=float(i),a=start+PI-index*PI/float(n)
      def f64 y=min(0.0,sin(a*0.8)*r)
      def f64 y2=min(sin((a+PI*k)*0.8),0.0)*r*k
      def f64 y3=y+y2,x=-hsize+index*spacing
      def int col=_hue(hsv,index*2.0/float(n))
      _point(c,x,y3,t,col,8)
      _point(c,x,y3+2.0*abs(y),t,col,8)
      sp.line(c,x,y3,x,y3+2.0*abs(y),2.0*t,col)
   }
}

;; 4. SpinnerWaveDots
fn _wave_dots(dict c,dict o) {
   def f64 r=_r(c),t=_th(o),start=_phase(c,o),height=_height(c)
   def f64 dots=_spacing(r,t,2.5)
   if dots<=0.0 || t<=0.0 { return }
   def list hsv=sp.rgb_hsv(int(c["color"]))
   def int lt=_lt(o)
   for i in range(ceil(dots)) {
      def f64 index=float(i),a=start+PI-index*PI/dots
      _point(c,-r+index*t*2.5,sin(a)*height/2.0,t,_hue(hsv,index*2.0/dots),lt)
   }
}

;; 5. SpinnerFadeDots
fn _fade_dots(dict c,dict o) {
   def f64 r=_r(c),t=_th(o),start=_phase(c,o),dots=_spacing(r,t,2.5)
   if dots<=0.0 || t<=0.0 { return }
   def int mode=_mode(o),lt=_lt(o),col=int(c["color"])
   for i in range(ceil(dots)) {
      def f64 a=PI-float(i)*PI/dots
      def f64 alpha=mode!=0 ? _spring(sin(sp.mod(start+a,2.0*PI))) : sin(start+a*0.8)
      _point(c,-r+float(i)*t*2.5,0.0,t,sp.fade(col,max(0.1,alpha)),lt)
   }
}

;; 6. SpinnerThreeDots
fn _three_dots(dict c,dict o) {
   def f64 t=_th(o),start=sp.mod(_phase(c,o),2.0*PI),offset=_r(c)/2.0
   def int lt=_lt(o),col=int(c["color"])
   def f64 ab=start<PI ? 0.0 : start
   def int na=start<PI ? 1 : 2
   for i in range(na) {
      def f64 a=ab+float(i)*PI-PI/2.0
      _point(c,-offset+sin(a)*offset,cos(a)*offset,t,col,lt)
   }
   def bool rest=start>PI && start<2.0*PI
   def f64 ba=rest ? 0.0 : start
   def int nb=rest ? 1 : 2
   for i in range(nb) {
      def f64 a=-ba+float(i)*PI+PI/2.0
      _point(c,offset+sin(a)*offset,cos(a)*offset,t,col,lt)
   }
}

;; 7. SpinnerFiveDots
fn _five_dots(dict c,dict o) {
   def f64 t=_th(o),start=sp.mod(_phase(c,o),4.0*PI),offset=_r(c)/2.0
   def int col=int(c["color"]),lt=_lt(o)
   ;; Four half-turn pairs, each fixed except during its own quarter-cycle.
   for j in range(4) {
      def bool moving=j==0 ? start<PI : (start>float(j)*PI && start<float(j+1)*PI)
      def f64 base=moving ? start : 0.0
      def int n=moving ? 2 : 1
      mut f64 x=0.0,y=0.0,angle=0.0
      if j==0 { x=-offset angle=-PI/2.0 }
      elif j==1 { y=offset }
      elif j==2 { y=-offset angle=-PI }
      else { x=offset angle=PI/2.0 }
      for i in range(n) {
         def f64 a=-base+float(i)*PI+angle
         _point(c,x+sin(a)*offset,y+cos(a)*offset,t,col,lt)
      }
   }
}

;; 8. SpinnerMultiFadeDots
fn _multi_fade_dots(dict c,dict o) {
   def f64 r=_r(c),t=_th(o),start=_phase(c,o),height=_height(c),dots=_spacing(r,t,2.5,32.0)
   if dots<=0.0 || t<=0.0 { return }
   def int n=ceil(dots),lt=_lt(o),col=int(c["color"])
   for j in range(n) {
      for i in range(n) {
         def f64 a=start-(PI-float(i*j)*PI/dots)
         _point(c,-r+float(i)*t*2.5,-height/2.0+float(j)*t*2.5,t,sp.fade(col,max(0.1,sin(a*0.8))),lt)
      }
   }
}

;; 9. SpinnerScaleDots
fn _scale_dots(dict c,dict o) {
   def f64 r=_r(c),t=_th(o),start=_phase(c,o),dots=_spacing(r,t,2.5)
   if dots<=0.0 || t<=0.0 { return }
   def int col=int(c["color"]),lt=_lt(o)
   for i in range(ceil(dots)) {
      def f64 a=start+PI-float(i)*PI/dots,x=-r+float(i)*t*2.5
      _point(c,x,0.0,t,sp.fade(col,0.1),lt)
      _point(c,x,0.0,t*sin(a*0.8),col,lt)
   }
}

;; 10. SpinnerMovingDots
fn _moving_dots(dict c,dict o) {
   def f64 r=_r(c),t=_th(o),width=2.0*r
   if width<=0.0 { return }
   def f64 start=sp.mod(_phase(c,o),width)
   def int n=sp.count(o,"dots",3),col=int(c["color"])
   for i in range(n) {
      def f64 offset=sp.mod(start+float(i)*width/float(n),width)
      mut f64 th=t
      if offset<t { th=offset }
      if offset>width-t { th=width-offset }
      _point(c,-r+offset-t,0.0,th,col,8)
   }
}

;; 11. SpinnerRotateDots
fn _rotate_dots(dict c,dict o) {
   def f64 r=_r(c),t=_th(o),start=_velocity_clock("SpinnerRotateDots",c,o)
   def int n=sp.count(o,"dots",2),mode=_mode(o),col=int(c["color"])
   def f64 angle=2.0*PI/float(n)
   _point(c,0.0,0.0,t,col,8)
   for i in range(n) {
      mut f64 a=start+float(i)*angle
      if mode==1 { a+=_spring(sin(a),angle,0.0) }
      elif mode==2 { a+=_infinity(start+float(i)*PI/float(n*2),1.0) }
      _polar_dot(c,r,a,t,col)
   }
   if mode==3 {
      def f64 bstart=_phase(c,o)
      for i in range(n) { _polar_dot(c,r,bstart+PI-float(i)*angle,t*0.5,col) }
   }
}

;; 12. SpinnerOrionDots
fn _orion_dots(dict c,dict o) {
   def f64 r=_r(c),t=_th(o),start=_velocity_clock("SpinnerOrionDots",c,o)
   def int arcs=sp.count(o,"arcs",4,1,32),col=int(c["color"])
   _point(c,0.0,0.0,t,col,8)
   for j in range(1,arcs) {
      def f64 ring=r*float(j)/float(arcs+1)
      for i in range(j+1) { _polar_dot(c,ring,start+float(i)*2.0*PI/float(j+1),t,col) }
   }
}

;; 13. SpinnerGalaxyDots
fn _galaxy_dots(dict c,dict o) {
   def f64 r=_r(c),t=_th(o),start=_velocity_clock("SpinnerGalaxyDots",c,o,true)
   def int arcs=sp.count(o,"arcs",4,1,32),col=int(c["color"])
   _point(c,0.0,0.0,t,col,8)
   for j in range(1,arcs) {
      def f64 ring=r*float(j)/float(arcs)
      for i in range(arcs) {
         def f64 a=start*(1.0+float(j)*0.1)+float(i)*2.0*PI/float(arcs)
         _polar_dot(c,ring,a,t,col)
      }
   }
}

;; 14. SpinnerIncDots
fn _inc_dots(dict c,dict o) {
   def f64 r=_r(c),t=_th(o),phase=_phase(c,o)
   ;; The upstream dots-1 denominator needs at least two dots.
   def int requested=sp.count(o,"dots",6,2,128),n=min(requested,32),col=int(c["color"])
   def f64 start=phase-sp.mod(phase,PI/float(requested))
   for i in range(n+1) {
      _polar_dot(c,r,start+float(i)*PI/float(n-1),t,sp.fade(col,max(0.1,float(i)/float(n))))
   }
}

;; 15. SpinnerIncFullDots
fn _inc_full_dots(dict c,dict o) {
   def f64 r=_r(c),t=_th(o),phase=_phase(c,o)
   def int n=sp.count(o,"dots",4,1,32),col=int(c["color"])
   def f64 offset=PI/float(n),start=phase-sp.mod(phase,offset)
   for i in range(n*2) { _polar_dot(c,r,start+float(i)*offset,t,sp.fade(col,0.1)) }
   for i in range(n) { _polar_dot(c,r,start+float(i)*offset,t,sp.fade(col,max(0.1,float(i)/float(n)))) }
}

;; 16. SpinnerIncScaleDots
fn _inc_scale_dots(dict c,dict o) {
   def f64 r=_r(c),t=_th(o),phase=_phase(c,o),angle=sp.num(o,"angle",0.0)
   def int requested=sp.count(o,"dots",6,1,128),n=min(requested,32),col=int(c["color"]),mode=_mode(o)
   def f64 offset=PI/float(requested),start=phase-sp.mod(phase,offset)
   for i in range(n+1) {
      mut f64 a=start+float(i)*offset
      a+=sp.ease(mode,[a,angle])
      _polar_dot(c,r,a,t*max(0.1,float(i)/float(n)),col)
   }
}

;; 17. SpinnerSomeScaleDots
fn _some_scale_dots(dict c,dict o) {
   def f64 r=_r(c),t=_th(o),phase=_phase(c,o)
   def int requested=sp.count(o,"dots",6,1,128),n=min(requested,32),col=int(c["color"]),mode=_mode(o)
   def f64 offset=PI/float(requested),start=phase-sp.mod(phase,offset)
   for j in range(4) {
      def f64 ring=r*(1.0-0.15*float(j)),scale=mode!=0 ? 1.0+float(j)*0.05 : 1.0
      for i in range(n+1) {
         def f64 a=start*scale+float(i)*offset
         def f64 th=t*max(0.1,float(i)/float(n))*(1.0-0.2*float(j))
         _polar_dot(c,ring,a,th,col)
      }
   }
}

;; 18. SpinnerDotsLoading
fn _dots_loading(dict c,dict o) {
   def f64 r=_r(c),t=_th(o),start=sp.mod(_phase(c,o),PI)
   def int col=int(c["color"]),bg=sp.ink(o,"bg",int(c["bg"]))
   def f64 r1=2.0*sin(start)*r
   def f64 startb=sp.mod(start,PI/2.0)
   def f64 lenb=startb<PI/2.0 ? abs(0.5*sin(start*2.0)*r) : r*0.5
   def f64 r2=r*0.25
   def f64 deltae=t-min(t,max(0.0,(2.0*r-r1+t+lenb)*0.25))
   def f64 deltag=min(t,abs(-2.0*r+r1+t+lenb)*0.25)
   sp.dot(c,-r,0.0,r2+deltag,bg)
   sp.dot(c,r+t,0.0,r2+deltae,bg)
   sp.rect(c,-r+r1-t-lenb,-t,-r+r1+t+lenb,t,col,t)
}

;; 19. SpinnerSquareRandomDots
fn _square_random_dots(dict c,dict o) {
   def f64 step=_r(c)*2.0/3.0,t=_th(o)
   def int col=int(c["color"]),bg=sp.ink(o,"bg",int(c["bg"]))
   ;; Replace process-global rand() with a deterministic hash of the
   ;; integer phase; highlight still changes only at an upstream step.
   def int epoch=int(sp.mod(_phase(c,o),1048576.0))
   mut int selected=0
   if epoch>0 {
      def int hash=((epoch*1103515245+12345)&2147483647)
      selected=(hash^(hash>>16))%9
   }
   def list poses=[[0,0],[1,0],[2,0],[2,1],[2,2],[1,2],[0,2],[0,1],[1,1]]
   for i in range(9) {
      def list p=poses.get(i,[0,0])
      sp.dot(c,(float(p[0])-1.0)*step,(float(p[1])-1.0)*step,t,i==selected ? col : bg)
   }
}

;; 20. SpinnerHboDots
fn _hbo_dots(dict c,dict o) {
   def f64 r=_r(c),t=_th(o),start=_phase(c,o,1.1),ryk=sp.num(o,"ryk",0.0)
   def f64 minfade=sp.num(o,"minfade",0.0)
   def int n=sp.count(o,"dots",6),mode=_mode(o),col=int(c["color"])
   for i in range(n) {
      def f64 index=float(i),ab=sp.ease(mode,[start+index*PI/(2.0*float(n)),PI,1.0,0.0])
      def f64 a=start+ab+2.0*PI*index/float(n)
      _point(c,sin(a)*r,ryk*cos(a)*r,t,sp.fade(col,max(minfade,sin(a+PI/2.0))),8)
   }
}

;; 21. SpinnerMoonDots
fn _moon_dots(dict c,dict o) {
   def f64 t=_th(o),a=sp.mod(_phase(c,o,1.1),2.0*PI),b=a+PI
   def int first=sp.ink(o,"first",int(c["color"])),second=sp.ink(o,"second",int(c["alt"]))
   def f64 xa=sin(a)*t,xb=sin(b)*t
   def bool front=a<PI/2.0 || a>PI+PI/2.0
   if front { _point(c,xa,0.0,t,first,16) }
   _point(c,xb,0.0,t,second,16)
   sp.ring(c,xb,0.0,t,1.0,first)
   if !front { _point(c,xa,0.0,t,first,16) }
}

;; 22. SpinnerTwinHboDots
fn _twin_hbo_dots(dict c,dict o) {
   def f64 r=_r(c),t=_th(o),start=_phase(c,o,1.1),ryk=sp.num(o,"ryk",0.0)
   def f64 minfade=sp.num(o,"minfade",0.0),delta=sp.num(o,"delta",0.0)
   def int n=sp.count(o,"dots",6),col=int(c["color"])
   for j in range(2) {
      def f64 sign=j==0 ? 1.0 : -1.0
      for i in range(n) {
         def f64 a=start+float(i)*2.0*PI/float(n)
         _point(c,sin(a)*r,sign*(ryk*cos(a)*r+r*delta),t,sp.fade(col,max(minfade,sin(a+PI/2.0))),8)
      }
   }
}

;; 23. SpinnerThreeDotsStar
fn _three_dots_star(dict c,dict o) {
   def f64 r=_r(c),t=_th(o),start=_phase(c,o,1.1),ryk=sp.num(o,"ryk",0.0)
   def f64 minfade=sp.num(o,"minfade",0.0),delta=sp.num(o,"delta",0.0)
   def int col=int(c["color"])
   def f64 a=-start,b=start,d=start+PI/4.0
   _point(c,sin(a)*r,-ryk*cos(a)*r+r*delta,t,sp.fade(col,max(minfade,sin(a+PI/2.0))),8)
   _point(c,sin(b)*r,-ryk*cos(b)*r-r*delta,t,sp.fade(col,max(minfade,sin(b+PI/2.0))),8)
   _point(c,sin(d)*r,-ryk*cos(d)*r-r*delta,t,sp.fade(col,max(minfade,sin(d+PI/2.0))),8)
}

;; 24. SpinnerSwingDots
fn _swing_dots(dict c,dict o) {
   def f64 r=_r(c),t=_th(o),start=_phase(c,o),height=_height(c)
   if height<=0.0 { return }
   def list hsv=sp.rgb_hsv(int(c["color"]))
   for i in range(2) {
      def f64 alpha=sp.mod(PI*float(i)/2.0+PI/4.0,PI)
      def f64 angle=sp.mod(start+PI/2.0*float(i),2.0*PI),b=r/10.0
      def f64 x=r*cos(angle)*cos(alpha)+b*sin(angle)*sin(alpha)
      def f64 y=b*sin(angle)*cos(alpha)-r*cos(angle)*sin(alpha)
      sp.dot(c,x,y,t*max(abs(y)/height*4.0,0.5),_hue(hsv,float(i)*0.5))
   }
}

;; 25. SpinnerDnaDots
fn _dna_dots(dict c,dict o) {
   def f64 r=_r(c),t=_th(o),height=_height(c),width=2.0*r,delta=sp.num(o,"delta",0.5)
   def f64 dots=_spacing(r,t,2.5),start=sp.mod(_phase(c,o),2.0*PI)
   if dots<=0.0 || t<=0.0 { return }
   def bool vertical=sp.flag(o,"mode",sp.num(o,"mode",0.0)!=0.0)
   def int col=int(c["color"]),lt=_lt(o)
   def list hsv=sp.rgb_hsv(col)
   for i in range(ceil(dots)) {
      def f64 index=float(i),a=start+PI-index*PI/dots,b=a+PI
      def f64 along=index*t*2.5-(vertical ? height : width)/2.0
      def f64 p=sin(a)*(vertical ? width : height)*delta,q=sin(b)*(vertical ? width : height)*delta
      def f64 th1=t*(1.0+sin(a+PI/2.0)*0.5),th2=t*(1.0+sin(b+PI/2.0)*0.5)
      def int hue=_hue(hsv,index*2.0/dots)
      if vertical {
         _point(c,p,along,th1,hue,lt)
         _point(c,q,along,th2,hue,lt)
         sp.line(c,p,along,q,along,t*0.5,col)
      } else {
         _point(c,along,p,th1,hue,lt)
         _point(c,along,q,th2,hue,lt)
         sp.line(c,along,p,along,q,t*0.5,col)
      }
   }
}

;; 26. Spinner3SmuggleDots
fn _smuggle_point(dict c,f64 r,f64 t,f64 height,f64 delta,f64 start,bool vertical,int lt,int col,f64 angle,int index,f64 k) {
   def f64 a=angle+k*start+k*(PI-float(index)*PI/2.0)
   def f64 pp=sin(a)*(vertical ? 2.0*r : height)*delta
   def f64 along=-(vertical ? height : 2.0*r)/2.0+float(index)*t*2.5
   def f64 th=t*(1.0+sin(a+PI/2.0)*0.3)
   if vertical { _point(c,pp,along,th,col,lt) }
   else { _point(c,along,pp,th,col,lt) }
}

fn _three_smuggle_dots(dict c,dict o) {
   def f64 r=_r(c),t=_th(o),height=_height(c),delta=sp.num(o,"delta",0.5)
   def f64 start=sp.mod(_phase(c,o,4.8),2.0*PI)
   def bool vertical=sp.flag(o,"mode",sp.num(o,"mode",0.0)!=0.0)
   def int lt=_lt(o),col=int(c["color"])
   _smuggle_point(c,r,t,height,delta,start,vertical,lt,col,0.0,1,-1.0)
   _smuggle_point(c,r,t,height,delta,start,vertical,lt,col,PI,2,1.0)
   _smuggle_point(c,r,t,height,delta,start,vertical,lt,col,PI/2.0,3,-1.0)
}

;; 27. SpinnerDotsTyping
fn _dots_typing(dict c,dict o) {
   def f64 r=_r(c),t=_th(o),phase=sp.mod(_phase(c,o,1.0),1.0)
   def int n=sp.count(o,"dots",3),col=int(c["color"])
   def int shown=min(n,int(phase*float(n+1))+1)
   def f64 step=2.0*r/float(n)
   for i in range(shown) { sp.dot(c,-r+(float(i)+0.5)*step,0.0,t,col) }
}

;; 28. SpinnerDotsStep
fn _dots_step(dict c,dict o) {
   def f64 r=_r(c),t=_th(o),phase=sp.mod(_phase(c,o,1.0),1.0)
   def int n=sp.count(o,"dots",3),col=int(c["color"]),k=min(n-1,int(phase*float(n)))
   sp.dot(c,-r+(float(k)+0.5)*2.0*r/float(n),0.0,t,col)
}

;; 29. SpinnerDotsGather
fn _dots_gather(dict c,dict o) {
   def f64 r=_r(c),t=_th(o),phase=sp.mod(_phase(c,o,0.5),1.0)
   def int n=sp.count(o,"dots",3),col=int(c["color"])
   def f64 tri=phase<0.5 ? phase*2.0 : 2.0-phase*2.0
   def f64 spread=1.0-tri,th=t*(1.0+0.5*tri)
   for i in range(n) {
      def f64 x=n>1 ? (float(i)/float(n-1)-0.5)*2.0*r*spread : 0.0
      sp.dot(c,x,0.0,th,col)
   }
}

;; 30. SpinnerDotsShift
fn _dots_shift(dict c,dict o) {
   def f64 t=_th(o),phase=sp.mod(_phase(c,o,0.5),1.0)
   def int col=int(c["color"])
   def f64 u=phase<0.5 ? phase*2.0 : 2.0-phase*2.0
   def f64 lx=u<0.5 ? (-3.33+1.33*u/0.5)*t : -2.0*t
   def f64 rx=u<0.5 ? 2.0*t : (2.0+1.33*(u-0.5)/0.5)*t
   sp.dot(c,lx,0.0,t,col)
   sp.dot(c,0.0,0.0,t,col)
   sp.dot(c,rx,0.0,t,col)
}

;; 31. SpinnerDotsOrbit
fn _dots_orbit(dict c,dict o) {
   def f64 t=_th(o),a=sp.mod(_phase(c,o,0.66),1.0)
   def int col=int(c["color"])
   def f64 p=a<0.5 ? a*2.0 : 2.0-a*2.0
   def f64 flip=a<0.5 ? 1.0 : -1.0,theta=-PI*p
   sp.dot(c,flip*(-3.47)*t,0.0,t,col)
   sp.dot(c,flip*3.47*p*t,0.0,t,col)
   sp.dot(c,flip*(1.73+1.73*cos(theta))*t,1.73*sin(theta)*t,t,col)
}

fn render(str name,dict c,dict o) bool {
   if name=="SpinnerBounceDots" { _bounce_dots(c,o) return true }
   if name=="SpinnerZipDots" { _zip_dots(c,o) return true }
   if name=="SpinnerDotsToPoints" { _dots_to_points(c,o) return true }
   if name=="SpinnerDotsToBar" { _dots_to_bar(c,o) return true }
   if name=="SpinnerWaveDots" { _wave_dots(c,o) return true }
   if name=="SpinnerFadeDots" { _fade_dots(c,o) return true }
   if name=="SpinnerThreeDots" { _three_dots(c,o) return true }
   if name=="SpinnerFiveDots" { _five_dots(c,o) return true }
   if name=="SpinnerMultiFadeDots" { _multi_fade_dots(c,o) return true }
   if name=="SpinnerScaleDots" { _scale_dots(c,o) return true }
   if name=="SpinnerMovingDots" { _moving_dots(c,o) return true }
   if name=="SpinnerRotateDots" { _rotate_dots(c,o) return true }
   if name=="SpinnerOrionDots" { _orion_dots(c,o) return true }
   if name=="SpinnerGalaxyDots" { _galaxy_dots(c,o) return true }
   if name=="SpinnerIncDots" { _inc_dots(c,o) return true }
   if name=="SpinnerIncFullDots" { _inc_full_dots(c,o) return true }
   if name=="SpinnerIncScaleDots" { _inc_scale_dots(c,o) return true }
   if name=="SpinnerSomeScaleDots" { _some_scale_dots(c,o) return true }
   if name=="SpinnerDotsLoading" { _dots_loading(c,o) return true }
   if name=="SpinnerSquareRandomDots" { _square_random_dots(c,o) return true }
   if name=="SpinnerHboDots" { _hbo_dots(c,o) return true }
   if name=="SpinnerMoonDots" { _moon_dots(c,o) return true }
   if name=="SpinnerTwinHboDots" { _twin_hbo_dots(c,o) return true }
   if name=="SpinnerThreeDotsStar" { _three_dots_star(c,o) return true }
   if name=="SpinnerSwingDots" { _swing_dots(c,o) return true }
   if name=="SpinnerDnaDots" { _dna_dots(c,o) return true }
   if name=="Spinner3SmuggleDots" { _three_smuggle_dots(c,o) return true }
   if name=="SpinnerDotsTyping" { _dots_typing(c,o) return true }
   if name=="SpinnerDotsStep" { _dots_step(c,o) return true }
   if name=="SpinnerDotsGather" { _dots_gather(c,o) return true }
   if name=="SpinnerDotsShift" { _dots_shift(c,o) return true }
   if name=="SpinnerDotsOrbit" { _dots_orbit(c,o) return true }
   false
}
