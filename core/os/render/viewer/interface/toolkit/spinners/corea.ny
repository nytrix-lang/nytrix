;; Native translation of ImSpinner imspinner.h, definitions 0..34.
;; Copyright (c) 2021-2022 Dalerank; MIT, pinned revision
;; 8a4e32433f4bfde358db761aec345823c342121c (see accompanying notice).
module core.os.render.viewer.interface.toolkit.spinners.corea(render)
use core
use core.math (sin,cos,sqrt,exp,ceil,floor,atan2,pow,min,max,abs)
use core.str as strings
use core.os.render.viewer.interface.toolkit.spinners.paint as sp

def f64 PI=3.141592653589793,TAU=6.283185307179586,HALF=1.5707963267948966,QUARTER=0.7853981633974483

fn _r(dict c) f64 { float(c["radius"]) }

fn _t(dict c) f64 { float(c["time"]) }

fn _w(dict o) f64 { max(0.01,sp.num(o,"thickness",2.0)) }

fn _phase(dict c,dict o) f64 { _t(c)*sp.num(o,"speed",2.8) }

fn _color(dict c,dict o) int { sp.ink(o,"color",int(c["color"])) }

fn _bg(dict c,dict o) int { sp.ink(o,"bg",int(c["bg"])) }

fn _c1(dict c,dict o) int { sp.ink(o,"color1",int(c["color"])) }

fn _c2(dict c,dict o) int { sp.ink(o,"color2",int(c["alt"])) }

fn _mode(dict o) int { int(sp.num(o,"mode",0.0)) }

fn _angle(dict o,f64 d=PI) f64 { sp.num(o,"angle",d) }

fn _segments(f64 r) int { int(max(4,sp.segments(abs(r)))) }

fn _clamp(f64 x,f64 lo=0.0,f64 hi=1.0) f64 { max(lo,min(hi,x)) }

fn _alpha(int col) f64 { float((col>>24)&255)/255.0 }

;; Some upstream functions assign alpha rather than multiplying it.
fn _with_alpha(int col,f64 a) int { (col&0xffffff)|(int(_clamp(a)*255.0+0.5)<<24) }

fn _infinity(f64 t,f64 a) f64 { def f64 s=sin(t) a*s*cos(t)/(1.0+s*s) }

fn _trifolium(f64 a,f64 k=1.0) f64 { -k*sin(3.0*a) }

fn _gravity(f64 t) f64 {
   ;; Upstream advances by 0.01 second steps, then stays on the floor.
   def f64 q=float(ceil(max(0.0,t)*100.0))*0.01
   max(0.0,1.0-0.4905*q*q)
}

fn _spring(f64 t) f64 { HALF*exp(-0.5*t)*cos(sqrt(7.5)*t)+HALF }

fn _outquad(f64 t) f64 { t*(2.0-t) }

fn _inoutquad(f64 t) f64 { t<0.5 ? 2.0*t*t : -1.0+(4.0-2.0*t)*t }

fn _inoutexpo(f64 t) f64 {
   if t==0.0 || t==1.0 { return t }
   t<0.5 ? 0.5*float(pow(2.0,20.0*t-10.0)) : 0.5*(2.0-float(pow(2.0,-20.0*t+10.0)))
}

fn _ease2(int mode,f64 t,f64 a) f64 {
   ;; The upstream template sometimes supplies only two floats even when
   ;; the selected easing reads four. Provide defined spring defaults.
   sp.ease(mode,[t,a,1.0,0.0])
}

fn _ease4(int mode,f64 t) f64 { sp.ease(mode,[t,PI,1.0,0.0]) }

fn _stroke(dict c,list points,f64 w,int color) {
   if points.len>=2 { sp.path(c,points,w,color) }
}

fn _arc_points(f64 radius,f64 begin,f64 step,int n,f64 x=0.0,f64 y=0.0,bool clover=false,f64 k=1.0,bool reverse=false) list {
   mut list p=[]
   for i in range(n) {
      def f64 a=begin+float(i)*step
      def f64 rr=clover ? radius*_trifolium(a,k) : radius
      p=p.append(sp.polar(rr,reverse ? -a : a,x,y))
   }
   p
}

fn _arc_n(dict c,f64 r,f64 a,f64 step,int n,f64 w,int col,f64 x=0.0,f64 y=0.0,bool clover=false,f64 k=1.0,bool reverse=false) {
   _stroke(c,_arc_points(r,a,step,n,x,y,clover,k,reverse),w,col)
}

fn _dot_polar(dict c,f64 r,f64 a,f64 size,int col,f64 x=0.0,f64 y=0.0) {
   ;; Dots and VDots explicitly use an eight-vertex filled circle.
   if size>0.0 { sp.poly(c,_arc_points(size,0.0,TAU/8.0,8,x+r*cos(a),y+r*sin(a)),col) }
}

fn _state(dict o) dict {
   if o.contains("state") && is_dict(o["state"]) { return o["state"] }
   {}
}

;; 0,1: rainbow arc sets. RainbowMix has its own HSV and speed law.
fn _rainbow(dict c,dict o,bool mix) {
   def f64 r=_r(c),t=_t(c),phase=_phase(c,o),w=_w(o)
   def int n=_segments(r),arcs=sp.count(o,"arcs",1,1,32),mode=_mode(o),col=_color(c,o)
   def f64 a_min=sp.num(o,"ang_min",0.0),a_max=sp.num(o,"ang_max",TAU)
   def f64 start=abs(sin(t)*float(n-5))
   def list hsv=sp.rgb_hsv(col)
   for i in range(arcs) {
      def f64 rb=r*float(i+1)/float(arcs)
      def f64 ab=mix ? 0.0 : _ease4(mode,phase+float(i)*HALF/float(arcs))
      def f64 lo=max(a_min,TAU*start/float(n)+PI*float(i)/float(arcs))+ab
      def f64 hi=min(a_max,TAU*float(n+3*(i+1))/float(n))-ab
      def f64 k=mix && mode!=0 ? 1.1-1.0/float(i+1) : 1.0
      def int ink=mix ? sp.hsv(float(hsv[0])+float(i)/float(arcs),float(hsv[1]),float(hsv[2])) : col
      _arc_n(c,rb,lo+phase*k,(hi-lo)/float(n),n,w,ink)
   }
}

;; 2: pulsing, rotated parametric heart.
fn _heart(dict c,dict o) {
   def f64 r=_r(c),phase=_phase(c,o),rot=sp.num(o,"ang_min",0.0),rb=r*max(0.8,sin(phase*2.0))
   def int n=int(_segments(r)*3/2)
   mut list points=[]
   for i in range(n) {
      def f64 a=TAU*float(i)/float(n),s=sin(a)
      def f64 x=rb*s*s*s,y= -(rb/16.0*(13.0*cos(a)-5.0*cos(2.0*a)-2.0*cos(3.0*a))-cos(4.0*a))
      points=points.append(sp.rot([x,y],rot))
   }
   _stroke(c,points,_w(o),_color(c,o))
}

;; 3,4: angled arc and its two offset/counterrotating circles variant.
fn _ang(dict c,dict o,bool eight) {
   mut f64 r=_r(c)
   def int n=_segments(r),mode=_mode(o),col=_color(c,o)
   def f64 phase=_phase(c,o),w=_w(o),angle=_angle(o),k=_clamp(sp.num(o,"rkoef",0.5))
   mut f64 b=0.0,kb=1.0
   if mode==1 { b=_gravity(sin(phase*1.1))*angle }
   elif mode==2 { r*=(0.8+cos(phase)*0.2) }
   elif mode==3 { b=_infinity(phase*1.1,1.0) }
   elif mode==4 && eight { b=_outquad(sin(phase*1.1))*angle }
   elif mode==5 && eight { kb=2.0 }
   if eight {
      def f64 ra=mode==4 ? r : r*k*kb,rb=mode==4 ? r : r*(1.0-k)*kb
      _arc_n(c,ra,phase-b,angle/float(n),n,w,col,r*(1.0-k),0.0,mode==4)
      _arc_n(c,rb,phase-b,angle/float(n),n,w,col,-r*k,0.0,mode==4,1.0,true)
   } else {
      _arc_n(c,r,phase,TAU/float(n-1),n,w,_bg(c,o),0.0,0.0,mode==4)
      _arc_n(c,r,phase-b,angle/float(n),n,w,col,0.0,0.0,mode==4)
   }
}

;; 5: concentric variable speed arcs with cumulative radius modulation.
fn _ang_mix(dict c,dict o) {
   mut f64 r=_r(c)
   def int n=_segments(r),arcs=sp.count(o,"arcs",4,1,32),mode=_mode(o)
   def f64 phase=_phase(c,o),angle=_angle(o),w=_w(o)
   for i in range(arcs) {
      def f64 start=phase*(1.1-1.0/float(i+1))
      if mode==2 { r*=(0.8+cos(start)*0.2) }
      def f64 rb=r*float(i+1)/float(arcs),b=mode==1 ? _gravity(sin(start*1.1))*angle : 0.0
      _arc_n(c,rb,start-b,angle/float(n),n,w,_color(c,o))
   }
}

;; 6: loading ring that grows, then consumes its differently hued arcs.
fn _loading_ring(dict c,dict o) {
   def f64 r=_r(c),start=sp.mod(_phase(c,o),PI),w=_w(o)
   def int n=_segments(r),segments=sp.count(o,"segments",5,1,32)
   ;; Preserve the pinned source's (TAU/n - 1) background step.
   _arc_n(c,r,0.0,TAU/float(n)-1.0,n*2,w,_bg(c,o))
   def list hsv=sp.rgb_hsv(_color(c,o))
   def f64 a=start<HALF ? 0.0 : (start-HALF)*4.0
   def f64 offset=(start<HALF ? TAU : TAU-a)/float(segments)
   def f64 delta=start<HALF ? sin(start)*offset : offset
   for i in range(segments) {
      def f64 begin=a-HALF+delta*float(i)
      def int col=sp.hsv(float(hsv[0])+2.0*float(i)/float(segments),float(hsv[1]),float(hsv[2]))
      _arc_n(c,r,begin,delta/float(n*2),n*2+1,w,col)
   }
}

;; 7: clock with two hands moving at the specified 2:1 ratio.
fn _clock(dict c,dict o) {
   def f64 r=_r(c),start=_phase(c,o),w=_w(o)
   def int col=_color(c,o)
   sp.ring(c,0.0,0.0,r,w,_bg(c,o))
   sp.line(c,0.0,0.0,cos(start)*r,sin(start)*r,w*2.0,col)
   sp.line(c,0.0,0.0,cos(start*0.5)*r*0.5,sin(start*0.5)*r*0.5,w*2.0,col)
}

;; 8: frame-persistent ring radius, with a deterministic 60Hz equivalent
;; when no state dictionary is supplied. Optional state stores radius_b.
fn _pulsar(dict c,dict o) {
   def f64 r=_r(c),w=_w(o),speed=sp.num(o,"speed",2.8),start=_phase(c,o)
   def f64 a=sp.mod(start,HALF),sr=_mode(o)==1 ? _infinity(a,_angle(o,0.0)) : a
   def f64 k=sin(sr)
   def bool seq=sp.flag(o,"sequence",true)
   def dict st=_state(o)
   mut f64 rb=1.0-k
   if seq {
      if o.contains("state") && is_dict(o["state"]) { rb=max(k,max(0.8,float(st.get("radius_b",0.8))-0.005*speed)) }
      else { rb=max(k,max(0.8,start>=HALF ? 1.0-0.3*a : 0.8)) }
   }
   if o.contains("state") && is_dict(o["state"]) { st["radius_b"]=rb }
   sp.ring(c,0.0,0.0,abs(k*r),w,_bg(c,o))
   sp.ring(c,0.0,0.0,abs((seq ? max(k,rb) : rb)*r),w,_bg(c,o))
}

;; 9: complementary filled discs, not the stroked Pulsar.
fn _double_fade(dict c,dict o) {
   def f64 r=_r(c),k=sin(sp.mod(_phase(c,o),HALF)),rb=1.0-k
   def int bg=_bg(c,o)
   sp.dot(c,0.0,0.0,k*r,sp.fade(bg,min(0.1,k)))
   sp.dot(c,0.0,0.0,rb*r,sp.fade(bg,min(0.3,rb)))
}

;; 10,11: phase-offset rings or discs, with distinct eased radius/alpha.
fn _twin_pulse(dict c,dict o,bool filled) {
   def f64 r=_r(c),start=_phase(c,o),w=_w(o)
   def int rings=sp.count(o,"rings",2,1,32),mode=_mode(o),col=_color(c,o)
   for i in range(rings) {
      def f64 k=sin(sp.mod(start+float(i)*PI/float(2*rings),HALF))
      def f64 a=k>0.5 ? 2.0-2.0*k : _alpha(col)
      def int tint=sp.fade(col,a)
      if filled { sp.dot(c,0.0,0.0,k*r,_with_alpha(tint,_alpha(tint)-_ease2(mode,start,_alpha(tint)))) }
      else { sp.ring(c,0.0,0.0,abs(k*r+_ease2(mode,start,r)),w,tint) }
   }
}

;; 12: paired expanding/contracting filled rounded squares per ring.
fn _fade_square(dict c,dict o) {
   def f64 r=_r(c),start=sp.mod(_phase(c,o),HALF),speed=sp.num(o,"speed",2.8)
   def int rings=sp.count(o,"rings",2,1,32),mode=_mode(o)
   def int col=_with_alpha(_color(c,o),0.8/float(1+rings))
   def f64 offset=TAU/float(_segments(r))
   for i in range(rings) {
      def f64 k=_clamp(sin(start*(1.0-float(i)/float(rings)))+_ease2(mode,offset,speed))
      def f64 p=k*r,q=(1.0-k)*r
      sp.rect(c,-p,-p,p,p,col,2.0)
      sp.rect(c,-q,-q,q,q,col,2.0)
   }
}

;; 13: three staggered radial line trains.
fn _circular_lines(dict c,dict o) {
   def f64 r=_r(c),start=sp.mod(_t(c)*sp.num(o,"speed",1.8),PI)
   def int lines=sp.count(o,"lines",8,1,64),mode=_mode(o),col=_color(c,o)
   for j in range(3) {
      def f64 offset=float(j)*PI/7.0,rmax=max(sin(min(start-offset,HALF)),0.3)*r,rmin=max(sin(min(start-QUARTER-offset,HALF)),0.3)*r
      def int tint=sp.fade(col,1.0-float(j)*0.3)
      for i in range(lines+1) {
         def f64 a=float(i)*TAU/float(lines)+_ease2(mode,offset,r)
         sp.line(c,cos(a)*rmin,sin(a)*rmin,cos(a)*rmax,sin(a)*rmax,1.0,tint)
      }
   }
}

;; 14: dots with pointer-controlled thickness band and radius modes.
fn _dots(dict c,dict o) {
   def f64 r=_r(c),w=_w(o)
   def int raw=sp.count(o,"dots",12,1,128),n=int(min(raw,32)),half=int(max(1,n/2)),mode=_mode(o),col=_color(c,o)
   def f64 step=TAU/float(raw),minth=sp.num(o,"minth",-1.0),base=minth<0.0 ? w/2.0 : minth
   def dict st=_state(o)
   mut f64 nextdot=sp.num(o,"nextdot",float(st.get("nextdot",0.0)))
   if nextdot<0.0 { nextdot=float(n) if o.contains("state") && is_dict(o["state"]) { st["nextdot"]=nextdot } }
   mut f64 start=_phase(c,o)
   if mode==1 { start=_infinity(start*1.1,1.0) }
   elif mode==4 { start=_outquad(sin(sp.mod(start,PI))) }
   elif mode==5 { start=_inoutexpo(sin(sp.mod(start,PI))) }
   for i in range(n+1) {
      def f64 fi=float(i),a=sp.mod(start+fi*step,TAU)
      def f64 rr=mode==2 ? _trifolium(a)*r : (mode==3 ? r*fi/float(n) : r)
      mut f64 th=base
      def bool active=nextdot+float(half)<float(n) ? (fi>nextdot && fi<nextdot+float(half)) : ((fi>nextdot && i<n) || i<int(nextdot+float(half))%n)
      if active { th=max(base,sin((fi-nextdot)*PI/float(half))*w) }
      _dot_polar(c,rr,-a,th,col)
   }
}

;; 15: rotating background dots and independent continuous foreground arc.
fn _vdots(dict c,dict o) {
   def f64 r=_r(c),w=_w(o)
   def int raw=sp.count(o,"dots",12,1,128),n=int(min(raw,32)),mdots=sp.count(o,"mdots",6,0,128)
   mut f64 start=_phase(c,o)
   if _mode(o)==1 { start+=_inoutquad(sin(sp.mod(start,PI))) }
   def int bg=sp.ink(o,"bgcolor",int(c["bg"]))
   for i in range(n+1) { _dot_polar(c,r,-sp.mod(start+float(i)*TAU/float(raw),TAU),w/2.0,bg) }
   _arc_n(c,r,start,TAU*float(mdots)/float(n*n),n,w,_color(c,o))
}

;; 16: four pairs of eight explicitly hue-offset rotating polygonal dots.
fn _kaleid(dict c,dict o) {
   def f64 r=_r(c),offset=r/2.0,start=sp.mod(_phase(c,o),TAU),w=_w(o)
   def int lt=sp.count(o,"lt",8,3,64)
   def list hsv=sp.rgb_hsv(_color(c,o))
   for group in range(4) {
      for i in range(2) {
         def f64 f=float(i),a=group==0 ? start-f*PI : (group==1 ? start+f*PI+HALF : (group==2 ? -start+f*PI+HALF : start-f*PI+QUARTER))
         def f64 x=sin(a)*offset+(group==0 ? -offset : (group==2 ? offset : 0.0))
         def f64 y=cos(a)*offset+(group==1 ? -offset : (group==3 ? offset : 0.0))
         def int col=sp.hsv(float(hsv[0])+float(group)*0.2+f*0.1,float(hsv[1]),float(hsv[2]),0.7)
         sp.poly(c,_arc_points(w,0.0,TAU/float(lt),lt,x,y),col)
      }
   }
}

;; 17: shrinking radii and sine-reflected variable length dot springs.
fn _thick_sin(dict c,dict o) {
   def f64 r=_r(c),start=sp.mod(_phase(c,o),TAU),dangle=sin(sp.mod(start,PI))*HALF,w=max(_w(o)*2.0*abs(cos(start)),1.0)
   def int nt=sp.count(o,"nt",1,1,10),lt=sp.count(o,"lt",8,1,64),mode=_mode(o),col=_color(c,o)
   def f64 step=PI/float(lt*2)
   for j in range(nt) {
      def f64 rr=r*(1.0-0.1*float(j)),k= -1.0-0.1*float(j)
      for i in range(lt*2) {
         if float(i+1)*step>dangle { break }
         mut f64 a=start+float(i)*step
         a+=_ease2(mode,a,dangle)
         if sin(a)<0.0 { a= -a }
         sp.poly(c,_arc_points(w,0.0,TAU/8.0,8,cos(a)*rr,k*sin(a)*rr),col)
      }
   }
}

;; 18: horizontal outlined squares with independent bouncing fill lines.
fn _square_spins(dict c,dict o) {
   def f64 r=_r(c),w=_w(o),start=_phase(c,o),dots=2.0*r/(w*2.5)
   def int count=int(min(128,ceil(dots))),col=_color(c,o)
   for i in range(count) {
      def f64 a=sp.mod(start+float(i)*HALF*0.7/dots,HALF),th=w*cos(a*0.8)*2.0,x= -r+float(i)*w*2.5
      sp.outline(c,x-w,-w,x+w,w,1.0,col)
      sp.line(c,x-w,-th+w,x+w-1.0,-th+w,1.0,col)
   }
}

;; 19: unequal radii, differently bounded arc growth, per-point easing.
fn _twin_ang(dict c,dict o) {
   def f64 r=_r(c),r1=sp.num(o,"radius1",r),r2=sp.num(o,"radius2",r*0.7),w=_w(o),angle=_angle(o),start=sp.mod(_phase(c,o),TAU)
   def int n=_segments(max(r1,r2)),mode=_mode(o)
   def f64 off=min(sp.mod(_t(c),1.5*PI),angle),step=angle*2.0/float(n)
   mut list p=[]
   for i in range(2*n+1) {
      if float(i)*step>2.0*off { break }
      def f64 b=_ease4(mode,start+float(i)*HALF/float(n)),a=start+b+float(i)*step
      p=p.append(sp.polar(r1,a))
   }
   _stroke(c,p,w,_c1(c,o))
   p=[]
   for i in range(int(n/2)) {
      if float(i)*step>off { break }
      def f64 b=_ease4(mode,start+float(i)*HALF/float(n)),a=start-b+float(i)*step
      p=p.append(sp.polar(r2,a))
   }
   _stroke(c,p,w,_c2(c,o))
}

;; 20: quantized angular filling over a static complete ring.
fn _filling(dict c,dict o) {
   def f64 r=_r(c),w=_w(o),start=sp.mod(_phase(c,o),TAU)
   def int n=_segments(r)
   def f64 step=TAU/float(n-1)
   _arc_n(c,r,0.0,step,n,w,_c1(c,o))
   mut list p=[]
   for i in range(n) {
      def f64 a=float(i)*step
      if a>start { break }
      p=p.append(sp.polar(r,a))
   }
   _stroke(c,p,w,_c2(c,o))
}

;; 21: upstream mutable colorbg is retained via an optional state dict.
;; Without it, each frame uses the caller's supplied colorbg; there is no
;; hidden global history shared between spinner instances.
fn _filling_mem(dict c,dict o) {
   def f64 r=_r(c),w=_w(o),start=sp.mod(_phase(c,o),TAU)
   def int n=_segments(r),col=_color(c,o)
   def f64 step=TAU/float(n-1)
   def dict st=_state(o)
   def int bg=st.contains("colorbg") ? sp.ink(st,"colorbg",_bg(c,o)) : sp.ink(o,"colorbg",_bg(c,o))
   _arc_n(c,r,0.0,step,n*4,w,bg)
   if start<0.02 && o.contains("state") && is_dict(o["state"]) { st["colorbg"]=col }
   mut list p=[]
   for i in range(n*4) {
      def f64 a=float(i)*step
      if a>start { break }
      p=p.append(sp.polar(r,a))
   }
   _stroke(c,p,w,col)
}

;; 22: filling a circular chord segment (not a radial pie wedge), with an
;; independently colored foreground disc hiding the middle.
fn _topup(dict c,dict o) {
   def f64 r=_r(c),r1=sp.num(o,"radius1",r),r2=sp.num(o,"radius2",r*0.7),start=sp.mod(_phase(c,o),PI)
   def int n=_segments(max(r1,r2))*2
   sp.dot(c,0.0,0.0,r1,_bg(c,o))
   if start>0.0 { sp.poly(c,_arc_points(r1,HALF-start,2.0*start/float(n),n+1),_color(c,o)) }
   sp.dot(c,0.0,0.0,r2,sp.ink(o,"fg",int(c["alt"])))
}

;; 23: reveal/conceal a pair of opposed 180-degree arcs. The last evaluated
;; angle of the inner path is used by the outer path, as in the header.
fn _twin180(dict c,dict o) {
   def f64 r=_r(c),r1=sp.num(o,"radius1",r),r2=sp.num(o,"radius2",r*0.7),w=_w(o),start=sp.mod(_phase(c,o),TAU),angle=_angle(o,QUARTER)
   def int n=_segments(max(r1,r2))*8,mode=_mode(o)
   def f64 off=sp.mod(_t(c),TAU),hi=min(off,PI),lo=max(0.0,off-PI),step=TAU/float(n)
   mut f64 ared=0.0
   mut list p=[]
   for i in range(int(n/2)+2) {
      def f64 d=float(i)*step
      ared=start+d+(mode==1 ? _infinity(start,angle) : 0.0)
      if d<lo { continue }
      if d>hi { break }
      p=p.append(sp.polar(mode==2 ? _trifolium(ared,-1.1)*r2 : r2,ared))
   }
   _stroke(c,p,w,_c2(c,o))
   p=[]
   for i in range(n*2+2) {
      def f64 d=float(i)*step,a=ared+lo+d
      if d<lo { continue }
      if d>hi { break }
      p=p.append(sp.polar(mode==2 ? _trifolium(a)*r1 : r1,a))
   }
   _stroke(c,p,w,_c1(c,o))
}

;; 24: independent speed1/speed2 and mirrored 360-degree draw windows.
fn _twin360(dict c,dict o) {
   def f64 r=_r(c),r1=sp.num(o,"radius1",r),r2=sp.num(o,"radius2",r*0.7),w=_w(o),t=_t(c)
   def f64 start1=sp.mod(t*sp.num(o,"speed1",2.8),TAU),start2=sp.mod(t*sp.num(o,"speed2",2.5),TAU)
   def int n=_segments(max(r1,r2))*4,mode=_mode(o)
   def f64 off=sp.mod(t,TAU),hi=min(off,PI)*2.0,lo=max(0.0,off-PI)*2.0,step=TAU/float(n)
   for k in range(2) {
      def f64 start=k==0 ? start1 : start2,rr=k==0 ? r2 : r1
      def f64 base=mode!=0 ? _spring(sin(sp.mod(start+float(k)*HALF,TAU))) : start
      mut list p=[]
      for i in range(n+2) {
         def f64 d=float(i)*step,a=base+d
         if d<lo { continue }
         if d>hi { break }
         p=p.append(sp.polar(rr,k==0 ? a : -a))
      }
      _stroke(c,p,w,k==0 ? _c2(c,o) : _c1(c,o))
   }
}

fn _mid(list a,list b) list { [(float(a[0])+float(b[0]))*0.5,(float(a[1])+float(b[1]))*0.5] }

;; 25: recursive triangle subdivision and angular phase fade. In the
;; pinned definition scale and mode are declared but never read.
fn _fade_tris(dict c,dict o) {
   def f64 r=_r(c),start=sp.mod(_phase(c,o),TAU)
   def int dim=sp.count(o,"dim",2,0,4),col=_color(c,o)
   def list a=[0.0,r],b=[sin(TAU/3.0)*r,cos(TAU/3.0)*r],d=[sin(TAU*2.0/3.0)*r,cos(TAU*2.0/3.0)*r]
   mut list tris=[[a,b,d]]
   for depth in range(dim) {
      mut list next=[]
      for tri in tris {
         def list p=tri[0],q=tri[1],s=tri[2]
         def list pq=_mid(p,q),qs=_mid(q,s),spoint=_mid(s,p)
         next=next.append([p,pq,spoint]).append([pq,qs,spoint]).append([pq,q,qs]).append([spoint,qs,s])
      }
      tris=next
   }
   for tri in tris {
      def list center=_mid(_mid(tri[0],tri[1]),tri[2])
      def f64 angle=sp.mod(atan2(-float(center[0]),float(center[1])),TAU)
      sp.poly(c,tri,sp.fade(col,1.0-max(0.1,sp.mod(start+angle,TAU)/TAU)))
   }
}

;; 26: full background radius1 plus eased arcs on radius2.
fn _ang_twin(dict c,dict o) {
   def f64 r=_r(c),r1=sp.num(o,"radius1",r),r2=sp.num(o,"radius2",r*0.7),start=_phase(c,o),w=_w(o),angle=_angle(o)
   def int n=_segments(max(r1,r2)),arcs=sp.count(o,"arcs",1,1,32),mode=_mode(o)
   sp.ring(c,0.0,0.0,r1,w,_bg(c,o))
   for i in range(arcs) {
      def f64 fi=float(i),b=_ease4(mode,start+fi*HALF/float(arcs))
      _arc_n(c,r2,start+b+TAU*fi/float(arcs),angle/float(n),n,w,_color(c,o))
   }
}

;; 27: full angular sweep split into rotating, alpha-graded segments.
fn _arc_rotation(dict c,dict o) {
   def f64 r=_r(c),start=_phase(c,o),w=_w(o)
   def int arcs=sp.count(o,"arcs",4,1,32),n=_segments(r),mode=_mode(o),col=_color(c,o)
   def f64 angle=TAU/float(arcs)
   for i in range(arcs) {
      def f64 fi=float(i),b=_ease4(mode,start+fi*HALF/float(arcs))
      _arc_n(c,r,start+b+angle*fi,angle/float(n),n+1,w,sp.fade(col,max(0.1,fi/float(arcs))))
   }
}

fn _fade_progress(f64 start,f64 a,f64 arc) f64 {
   start>a && start<a+arc ? 1.0-(start-a)/arc : (start<a ? 1.0 : 0.0)
}

;; 28: static arcs whose visible alpha progresses through two full turns.
fn _arc_fade(dict c,dict o) {
   def f64 r=_r(c),start=sp.mod(_phase(c,o),PI*4.0),w=_w(o)
   def int arcs=sp.count(o,"arcs",4,1,32),n=_segments(r),mode=_mode(o),col=_color(c,o)
   def f64 angle=TAU/float(arcs)
   for i in range(arcs) {
      def f64 a=angle*float(i),p=_fade_progress(start<TAU ? start : start-TAU,a,angle),woff=_ease2(mode,start-a,4.0)
      def f64 alpha=max(0.05,start<TAU ? 1.0-p-woff : p+woff)
      _arc_n(c,r,a-HALF-QUARTER,angle/float(n),n+2,w,_with_alpha(col,alpha))
   }
}

;; 29: two differently sized, counterrotating pairs of fade arcs.
fn _simple_arc_fade(dict c,dict o) {
   def f64 r=_r(c),start=sp.mod(_phase(c,o),PI*4.0),w=_w(o)
   def int n=_segments(r),col=_color(c,o)
   for i in range(2) {
      def f64 a=HALF*float(i),p=_fade_progress(start<TAU ? start : start-TAU,a,HALF),rr=r*(1.0+float(i)*0.3)
      def int tint=_with_alpha(col,max(0.05,start<TAU ? 1.0-p : p))
      def f64 begin=(i>0 ? -start : start)+a-HALF-QUARTER
      _arc_n(c,rr,begin,HALF/float(n),n+2,w,tint)
      _arc_n(c,rr,begin+PI,HALF/float(n),n+2,w,tint)
   }
}

;; 30: four static sides fade independently, with upstream half-width
;; offsets preserving the slightly overlapping square corners.
fn _square_fade(dict c,dict o) {
   def f64 r=_r(c)*1.4,start=sp.mod(_phase(c,o),PI*4.0),w=_w(o),ht=w/2.0
   def int col=_color(c,o)
   for i in range(4) {
      def f64 a=HALF*float(i),p=_fade_progress(start<TAU ? start : start-TAU,a,HALF),ang=a-QUARTER
      def int tint=_with_alpha(col,max(0.05,start<TAU ? 1.0-p : p))
      def f64 dx=i==0 ? -ht : (i==2 ? ht : 0.0),dy=i==1 ? -ht : (i==3 ? ht : 0.0)
      sp.line(c,cos(ang)*r+dx,sin(ang)*r+dy,cos(ang-HALF)*r+dx,sin(ang-HALF)*r+dy,w,tint)
   }
}

;; 31: the selected ASCII glyph is sampled from coverage supplied by the
;; native font adapter. Each covered texel emits the same two concentric
;; dots as upstream; no substitute letter shape or alias.
fn _ascii_points(dict c,dict o) {
   def list chars=sp.chars(to_str(o.get("text","")))
   if chars.len==0 { return }
   def str ch=to_str(chars[int(sp.mod(_phase(c,o),float(chars.len)))])
   def dict glyphs=c.get("glyph_pixels",{})
   if !glyphs.contains(ch) {
      ;; The facade must supply genuine raster coverage; report missing
      ;; data distinctly from a legitimately empty (e.g. space) glyph.
      c["missing_glyph_pixels"]=ch
      return
   }
   def list rows=glyphs[ch]
   if rows.len==0 { return }
   def int h=rows.len,w=rows[0].len
   if w<=0 || h<=0 { return }
   if w>128 || h>128 { c["missing_glyph_pixels"]=ch return }
   def f64 r=_r(c),th=_w(o),px=2.0*r/float(w),py=2.0*(r+sp.num(c,"frame_padding_y",0.0))/float(h)
   def int col=_color(c,o)
   for x in range(w) {
      for y in range(h) {
         def f64 alpha=_clamp(float(rows[y][x]))
         if alpha<=0.0 { continue }
         def f64 xx= -r+float(x)*px,yy= -r+float(y)*py
         sp.dot(c,xx,yy,th*1.5,sp.fade(0x80808080,alpha))
         sp.dot(c,xx,yy,th,sp.fade(col,alpha))
      }
   }
}

;; 32: the original seven-segment digit and Latin letter table, ordered
;; g,f,e,d,c,b,a. Unsupported characters are intentionally blank.
fn _seven_segments(dict c,dict o) {
   def list chars=sp.chars(to_str(o.get("text","")))
   if chars.len==0 { return }
   def str ch=to_str(chars[int(sp.mod(_phase(c,o),float(chars.len)))])
   def int code=strings.ord(ch)
   mut int index= -1
   if code>=48 && code<=57 { index=code-48 }
   elif code>=65 && code<=90 { index=code-65+10 }
   elif code>=97 && code<=122 { index=code-97+10 }
   if index<0 { return }
   def list table=[
      "0111111","0000110","1011011","1001111","1100110","1101101","1111101","0000111","1111111","1101111",
      "1110111","1111100","0111001","1011110","1111001","1110001","0111101","1110100","0110000","0011110",
      "1110101","0111000","0010101","0110111","0111111","1110011","1100111","0110011","1101101","1111000",
      "0111110","0101110","0101010","1110110","1101110","1001011"
   ]
   def str pattern=table[index]
   def f64 r=_r(c),th=_w(o),half=r*0.5
   def list segments=[[-half,0.0,half,0.0],[-half-th,0.0,-half-th,-r],[-half-th,r,-half-th,th],[-half,r,half,r],[half+th,r,half+th,th],[half+th,0.0,half+th,-r],[-half,-r,half,-r]]
   for i in range(7) {
      if strings.ord_at(pattern,i)!=49 { continue }
      def list seg=segments[i]
      sp.line(c,float(seg[0]),float(seg[1]),float(seg[2]),float(seg[3]),th,_color(c,o))
   }
}

;; 33: one persistent starting corner, a square traced side by side,
;; followed by the pinned three-second reset dwell.
fn _square_fill(dict c,dict o) {
   def f64 r=_r(c)*1.4,w=_w(o),ht=w/2.0,start=sp.mod(_phase(c,o),TAU+3.0)
   def int col=_color(c,o)
   def f64 x=cos(-PI*0.75)*r,y=sin(-PI*0.75)*r
   mut int tint=col
   if start>TAU {
      def f64 delta=(start-TAU)/3.0
      if delta<0.5 { tint=_with_alpha(col,1.0-delta*2.0) }
      ;; Upstream uses color, not the computed fading-in copy, here.
   }
   sp.line(c,x-ht,y,x+ht,y,w,tint)
   if start>=TAU { return }
   for i in range(4) {
      def f64 a=HALF*float(i),p=1.0-_fade_progress(start,a,HALF),ang=a-QUARTER
      mut f64 x1=cos(ang-HALF)*r,y1=sin(ang-HALF)*r,x2=cos(ang)*r,y2=sin(ang)*r
      if i==0 { x1+=ht x2-=ht x2=sp.lerp(x1,x2,p) }
      elif i==1 { y1-=ht y2-=ht y2=sp.lerp(y1,y2,p) }
      elif i==2 { x1+=ht x2+=ht x2=sp.lerp(x1,x2,p) }
      else { y1+=ht y2-=ht y2=sp.lerp(y1,y2,p) }
      sp.line(c,x1,y1,x2,y2,w,col)
   }
}

;; 34: four fixed corner dots and simultaneous growing/receding sides.
fn _square_loading(dict c,dict o) {
   def f64 r=_r(c)*1.4,w=_w(o),ht=w/2.0,start=sp.mod(_phase(c,o),TAU)
   def int col=_color(c,o)
   for i in range(4) {
      def f64 a=HALF*float(i)-QUARTER,x=cos(a)*r,y=sin(a)*r
      sp.line(c,x-ht,y,x+ht,y,w,col)
   }
   def bool grow=start<PI
   def f64 p=grow ? start/PI : 1.0-(start-PI)/PI
   for i in range(4) {
      def f64 a=HALF*float(i)-QUARTER
      mut f64 x1=cos(a-HALF)*r,y1=sin(a-HALF)*r,x2=cos(a)*r,y2=sin(a)*r
      if i==0 { x1-=ht x2+=ht }
      elif i==1 { y1-=ht y2+=ht }
      elif i==2 { x1+=ht x2-=ht }
      else { y1+=ht y2-=ht }
      if i==0 || i==2 {
         if grow { x2=sp.lerp(x1,x2,p) } else { x1=sp.lerp(x1,x2,1.0-p) }
      } else {
         if grow { y2=sp.lerp(y1,y2,p) } else { y1=sp.lerp(y1,y2,1.0-p) }
      }
      sp.line(c,x1,y1,x2,y2,w,col)
   }
}

fn render(str name,dict c,dict o) bool {
   if name=="SpinnerRainbow" { _rainbow(c,o,false) }
   elif name=="SpinnerRainbowMix" { _rainbow(c,o,true) }
   elif name=="SpinnerRotatingHeart" { _heart(c,o) }
   elif name=="SpinnerAng" { _ang(c,o,false) }
   elif name=="SpinnerAng8" { _ang(c,o,true) }
   elif name=="SpinnerAngMix" { _ang_mix(c,o) }
   elif name=="SpinnerLoadingRing" { _loading_ring(c,o) }
   elif name=="SpinnerClock" { _clock(c,o) }
   elif name=="SpinnerPulsar" { _pulsar(c,o) }
   elif name=="SpinnerDoubleFadePulsar" { _double_fade(c,o) }
   elif name=="SpinnerTwinPulsar" { _twin_pulse(c,o,false) }
   elif name=="SpinnerFadePulsar" { _twin_pulse(c,o,true) }
   elif name=="SpinnerFadePulsarSquare" { _fade_square(c,o) }
   elif name=="SpinnerCircularLines" { _circular_lines(c,o) }
   elif name=="SpinnerDots" { _dots(c,o) }
   elif name=="SpinnerVDots" { _vdots(c,o) }
   elif name=="Spinner4Caleidospcope" { _kaleid(c,o) }
   elif name=="SpinnerThickToSin" { _thick_sin(c,o) }
   elif name=="SpinnerSquareSpins" { _square_spins(c,o) }
   elif name=="SpinnerTwinAng" { _twin_ang(c,o) }
   elif name=="SpinnerFilling" { _filling(c,o) }
   elif name=="SpinnerFillingMem" { _filling_mem(c,o) }
   elif name=="SpinnerTopup" { _topup(c,o) }
   elif name=="SpinnerTwinAng180" { _twin180(c,o) }
   elif name=="SpinnerTwinAng360" { _twin360(c,o) }
   elif name=="SpinnerFadeTris" { _fade_tris(c,o) }
   elif name=="SpinnerAngTwin" { _ang_twin(c,o) }
   elif name=="SpinnerArcRotation" { _arc_rotation(c,o) }
   elif name=="SpinnerArcFade" { _arc_fade(c,o) }
   elif name=="SpinnerSimpleArcFade" { _simple_arc_fade(c,o) }
   elif name=="SpinnerSquareStrokeFade" { _square_fade(c,o) }
   elif name=="SpinnerAsciiSymbolPoints" { _ascii_points(c,o) }
   elif name=="SpinnerSevenSegments" { _seven_segments(c,o) }
   elif name=="SpinnerSquareStrokeFill" { _square_fill(c,o) }
   elif name=="SpinnerSquareStrokeLoading" { _square_loading(c,o) }
   else { return false }
   true
}
