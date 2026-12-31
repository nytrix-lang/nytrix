;; Native port of ImSpinner, imspinner.h definitions 35..68.
;; Copyright (c) 2021-2022 Dalerank (MIT).
;; Upstream: https://github.com/dalerank/imspinner
;; Pinned revision 8a4e32433f4bfde358db761aec345823c342121c.
;; See the spinner facade's MIT notice. Geometry is relative to the center.
module core.os.render.viewer.interface.toolkit.spinners.coreb(render)
use core
use core.math (sin,cos,sqrt,exp,pow,floor,min,max,clamp,abs)
use core.os.render.viewer.interface.toolkit.spinners.paint as sp

fn _pi() f64 { 3.141592653589793 }

fn _tau() f64 { 6.283185307179586 }

;; C++ fmod preserves the dividend sign, notably for shadow trails before
;; time zero. sp.mod is positive, so retain the upstream sign here.
fn _rem(f64 x,f64 p) f64 { x<0.0 ? -sp.mod(-x,p) : sp.mod(x,p) }

fn _alpha(int ink,f64 a) int {
   ;; Upstream sometimes assigns ImColor.Value.w, rather than multiplying it.
   (ink&0xffffff)|(int(clamp(a,0.0,1.0)*255.0+0.5)<<24)
}

fn _piece(f64 start,f64 a,f64 span) f64 {
   ;; Exact upstream falling opacity, including its strict boundary tests.
   if start>a && start<a+span { return 1.0-(start-a)/span }
   start<a ? 1.0 : 0.0
}

fn _fade_cycle(f64 start,f64 a,f64 span) f64 {
   start<_tau() ? 1.0-_piece(start,a,span) : _piece(start-_tau(),a,span)
}

fn _quad(f64 t) f64 { t<0.5 ? 2.0*t*t : -1.0+(4.0-2.0*t)*t }

fn _expo(f64 t) f64 {
   if t==0.0 { return 0.0 }
   if t==1.0 { return 1.0 }
   t<0.5 ? 0.5*float(pow(2.0,20.0*t-10.0)) : 0.5*(2.0-float(pow(2.0,-20.0*t+10.0)))
}

fn _spring(f64 t,f64 a=1.5707963267948966,f64 b=1.5707963267948966) f64 {
   exp(-0.5*t)*cos(sqrt(10.0)*sqrt(0.75)*t)*a+b
}

fn _gravity(f64 t) f64 {
   ;; Equivalent to damped_gravity's 0.01-second step loop for the input
   ;; domain used by the upstream bouncers (sin of phase, in [-1,1]).
   def f64 q=max(0.0,t)
   def int whole=int(floor(q*100.0))
   def f64 elapsed=float(whole)*0.01<q ? float(whole+1)*0.01 : float(whole)*0.01
   max(0.0,1.0-0.4905*elapsed*elapsed)
}

fn _ball(dict c,f64 r,f64 a,f64 size,int ink) {
   if size>0.0 { sp.dot(c,r*cos(a),r*sin(a),size,ink) }
}

fn _stroke(dict c,list a,list b,f64 width,int ink) {
   if width>0.0 {
      sp.line(c,float(a[0]),float(a[1]),float(b[0]),float(b[1]),width,ink)
   }
}

fn _segment(dict c,f64 r,f64 a,f64 b,f64 width,int ink) {
   if width>0.0 {
      sp.line(c,r*cos(a),r*sin(a),r*cos(b),r*sin(b),width,ink)
   }
}

fn _arc_samples(dict c,f64 r,f64 start,f64 step,int n,f64 width,int ink) {
   ;; Many upstream PathStroke calls are half-open, unlike AddCircle.
   if n<2 || width<=0.0 { return }
   mut list pts=[]
   for i in range(n) {
      pts=pts.append(sp.polar(r,start+float(i)*step))
   }
   sp.path(c,pts,width,ink)
}

@noinline
fn _polygon(f64 r,f64 start,int n,f64 x=0.0,f64 y=0.0) list {
   mut list pts=[]
   for i in range(n) {
      pts=pts.append(sp.polar(r,start+float(i)*_tau()/float(n),x,y))
   }
   pts
}

fn _square_loading(dict c,f64 r,f64 th,f64 p,int ink) {
   def f64 start=_rem(p,_tau()+_pi()*0.5)
   def f64 a0=-_pi()*0.25+(start>_tau() ? start*2.0 : 0.0)
   def f64 rr=r*1.4
   def list corners=_polygon(rr,a0,4)
   for i in range(4) {
      _stroke(c,corners[(i+3)%4],corners[i],th,ink)
   }
   if start<_tau() {
      def list lo=sp.polar(rr*0.8,a0+_pi())
      def list hi=sp.polar(rr*0.8,a0)
      def f64 y=float(lo[1])+start/_tau()*(float(hi[1])-float(lo[1]))
      sp.rect(c,float(lo[0]),float(lo[1]),float(hi[0]),y,ink)
   }
}

fn _filled_arc_fade(dict c,dict o,f64 r,f64 p,int ink,int mode,int n) {
   def f64 start=_rem(p,_tau()*2.0)
   def int arcs=sp.count(o,"arcs",4,1,64)
   def f64 span=_tau()/float(arcs)
   for i in range(arcs) {
      def f64 a=span*float(i),alpha=_fade_cycle(start,a,span)
      def f64 rr=mode==1 ? r*alpha : r
      ;; Inclusive num_segments+1 upstream sample adds one angular step.
      sp.sector(c,0.0,0.0,rr,a-_pi()*0.75,a+span+span/float(n)-_pi()*0.75,_alpha(ink,alpha))
   }
}

fn _points_roller(dict c,dict o,f64 r,f64 th,f64 p,f64 speed,int ink) {
   def int points=sp.count(o,"points",8,2,64),circles=sp.count(o,"circles",2,1,16)
   def f64 span=_tau()/float(points)
   ;; The upstream divisor points/2 is integer division.
   def f64 start=_rem(p,_pi()/float(int(points/2)))
   for j in range(circles) {
      def f64 rr=r*(1.0-float(j)/float(circles+2))
      def f64 adv=_tau()*float(j)/float(circles)
      for i in range(points) {
         def f64 a=span*float(i)
         def f64 alpha=1.0-(a+start*speed)/_tau()
         ;; Keep the supplied RGB (upstream's unmasked shift can saturate
         ;; channels); its alpha is explicitly replaced by the fade.
         _ball(c,rr,start+adv+a-_pi()*0.75,th,_alpha(ink,alpha))
      }
   }
   ;; rspeed is accepted by the facade; upstream increments an unused
   ;; dspeed in this definition, so it has no visual effect here either.
}

fn _points_arc_bounce(dict c,dict o,f64 r,f64 th,f64 p,int ink) {
   def f64 start=_rem(p,_tau()*2.0),rspeed=sp.num(o,"rspeed",0.0)
   def int points=sp.count(o,"points",4,1,64),circles=sp.count(o,"circles",2,1,16)
   def f64 span=_tau()/float(points)
   for j in range(circles) {
      def f64 rr=r*(1.0-float(j)/float(circles+2))
      def f64 dspeed=rspeed*float(j+1),adv=_pi()*float(j)
      for i in range(points) {
         def f64 a=span*float(i),alpha=_fade_cycle(start,a,span)
         _ball(c,rr*alpha,start*dspeed+adv+a-_pi()*0.75,th,_alpha(ink,alpha))
      }
   }
}

fn _filled_arc_color(dict c,dict o,f64 r,f64 p,int ink,int bg) {
   def f64 start=_rem(p,_tau())
   def int arcs=sp.count(o,"arcs",4,1,64)
   def f64 span=_tau()/float(arcs)
   sp.dot(c,0.0,0.0,r,bg)
   for i in range(arcs) {
      def f64 a=span*float(i),alpha=1.0-_piece(start,a,span)
      sp.sector(c,0.0,0.0,r,a-_pi()*0.5,a+span-_pi()*0.5,_alpha(ink,alpha))
   }
}

fn _filled_arc_ring(dict c,dict o,f64 r,f64 th,f64 p,int ink,int bg) {
   def f64 start=_rem(p,_tau()+_pi()*0.25)
   def int arcs=sp.count(o,"arcs",4,1,64)
   def f64 span=_tau()/float(arcs)
   sp.ring(c,0.0,0.0,r,th,bg)
   for i in range(arcs) {
      def f64 a=span*float(i)
      def f64 alpha=start>_tau() ? (start-_tau())/(_pi()*0.25) : _piece(start,a,span)
      sp.arc(c,0.0,0.0,r,a-_pi()*0.5,a+span-_pi()*0.5,th,sp.fade(ink,max(0.0,1.0-alpha)))
   }
}

fn _arc_wedges(dict c,dict o,f64 r,f64 p,int ink,int mode) {
   def int arcs=sp.count(o,"arcs",4,1,64)
   def f64 span=_tau()/float(arcs)
   def list hsv=sp.rgb_hsv(ink)
   for i in range(arcs) {
      def f64 ab=sp.ease(mode,[p+float(i)*_pi()*0.5/float(arcs),_pi(),1.0,0.0])
      def f64 a=_rem(p*1.05*float(i+1),_tau())+ab+span*float(i)-_pi()*0.5
      sp.sector(c,0.0,0.0,r,a,a+span,sp.hsv(float(hsv[0])+float(i)/float(arcs),float(hsv[1]),float(hsv[2]),0.7))
   }
}

fn _twin_ball(dict c,dict o,f64 r,f64 th,f64 p,int ink,int bg,int mode) {
   def f64 r1=max(0.0,sp.num(o,"radius1",r)),r2=max(0.0,sp.num(o,"radius2",r*0.6875))
   def f64 bth=max(0.0,sp.num(o,"b_thickness",th*1.25))
   def int balls=sp.count(o,"balls",2,1,64),ball=sp.ink(o,"ball",ink)
   sp.ring(c,0.0,0.0,r1,th,bg)
   for i in range(balls) {
      def f64 ab=sp.ease(mode,[p+float(i)*_pi()*0.5/float(balls),_pi(),1.0,0.0])
      _ball(c,r2,_tau()*float(i)/float(balls)+p+ab,bth,ball)
   }
}

fn _solar_balls(dict c,dict o,f64 r,f64 th,f64 p,int ink,int bg) {
   def int balls=sp.count(o,"balls",4,1,64),ball=sp.ink(o,"ball",ink)
   for i in range(balls) {
      def f64 rr=r/float(balls)*1.3*float(i+1)
      sp.ring(c,0.0,0.0,rr,th*0.3,bg)
   }
   for i in range(balls) {
      def f64 rr=r/float(balls)*1.3*float(i+1)
      _ball(c,rr,p*(1.0+0.1*float(i)),th,ball)
   }
}

fn _solar_scale_balls(dict c,dict o,f64 r,f64 th,f64 p,int ink) {
   def int balls=sp.count(o,"balls",4,1,64),ball=sp.ink(o,"ball",ink)
   def f64 start=_rem(p,_pi()*16.0)
   for i in range(balls) {
      def f64 rr=r/float(balls)*1.3*float(i+1)
      _ball(c,rr,start*(1.0+0.1*float(i)),th*2.0/float(balls)*float(i),ball)
   }
}

fn _solar_arcs(dict c,dict o,f64 r,f64 th,f64 p,int ink,int bg,int n) {
   def int balls=sp.count(o,"balls",4,1,64),ball=sp.ink(o,"ball",ink)
   def int half=max(2,int(n/2))
   for i in range(balls) {
      def f64 rr=r/float(balls)*1.3*float(i+1),mul=i%2==1 ? -1.0 : 1.0
      _arc_samples(c,rr,0.0,_pi()/float(half)*mul,half+1,th*0.8,bg)
   }
   for i in range(balls) {
      def f64 rr=r/float(balls)*1.3*float(i+1),mul=i%2==1 ? -1.0 : 1.0
      def f64 a=_rem(p*(1.0+0.1*float(i)),_tau())
      sp.dot(c,cos(a)*rr,abs(sin(a)*rr)*mul,th,ball)
   }
}

fn _moving_arcs(dict c,dict o,f64 r,f64 th,f64 p,int ink,int n) {
   def f64 start=_rem(p,_tau())
   def int arcs=sp.count(o,"arcs",4,1,64)
   for i in range(arcs) {
      def f64 rr=r/float(arcs)*1.3*float(i+1)
      def f64 a=_spring(sin(_rem(start+float(i)*_pi()/float(arcs),_tau())))
      def f64 angle=max(_pi()*0.5,(1.0-float(i)/float(arcs))*_pi())
      _arc_samples(c,rr,a,angle/float(n),n,th,ink)
   }
}

fn _rainbow_circle(dict c,dict o,f64 r,f64 th,f64 p,int ink,int n) {
   def int arcs=sp.count(o,"arcs",4,1,64)
   def f64 mode=sp.num(o,"mode",1.0),step=_pi()/float(n*2)
   def list hsv=sp.rgb_hsv(ink)
   for i in range(arcs) {
      def f64 angle=min(_pi(),_pi()-_rem(p,_pi()*1.625)+_pi()*0.5/float(arcs)*float(i))
      def f64 rr=r/float(arcs)*1.1*float(i+1)
      def int col=sp.hsv(float(hsv[0])+float(i)*0.8/float(arcs),float(hsv[1]),float(hsv[2]))
      def int segments=max(0,int(angle/step))
      for j in range(2) {
         def f64 mul=j%2==1 ? -1.0 : 1.0
         def f64 py=0.5*mul*th,alpha_start=j%2==1 ? 0.0 : _pi()*mode
         mut list pts=[]
         for k in range(segments+2) {
            def f64 a=float(k)*step
            pts=pts.append([cos(_pi()-alpha_start-a)*rr,sin(a)*rr*mul+py])
         }
         sp.path(c,pts,th*0.8,col)
      }
   }
}

fn _bounce_ball(dict c,dict o,f64 r,f64 th,f64 p,f64 seconds,int ink) {
   def int dots=sp.count(o,"dots",1,1,64),iterations=sp.flag(o,"shadow",false) ? 4 : 1
   def list coeff=[0.1,0.15,0.17,0.25,0.31,0.19,0.08,0.24,0.9]
   ;; Upstream advances hmax by 0.01 and unused vtime by 0.05 per draw.
   ;; With no caller-owned state, emulate the height clock at nominal 60 Hz
   ;; for deterministic absolute-time rendering.
   mut f64 hmax=1.01+max(0.0,seconds)*0.6
   def any supplied=o.get("state",nil)
   if is_dict(supplied) {
      def dict state=supplied
      hmax=float(state.get("hmax",1.0))+0.01
      state["hmax"]=hmax
      state["vtime"]=float(state.get("vtime",0.0))+0.05
   }
   def f64 height=_gravity(sin(_rem(hmax,_pi())))*r
   for j in range(iterations) {
      def int col=sp.fade(ink,1.0-0.15*float(j))
      for i in range(dots) {
         def f64 start=_rem(p*(1.0+float(coeff[i%9]))-_pi()/12.0*float(j),_pi())
         def f64 sign=i%2==0 ? 1.0 : -1.0
         def f64 offset=i==0 ? 0.0 : float(floor(float(i+1)/2.0+0.1))*sign*2.0*th
         sp.dot(c,offset,r-sin(start)*2.0*height,th,col)
      }
   }
}

fn _pulsar_ball(dict c,dict o,f64 r,f64 th,f64 p,int ink,int mode,int n) {
   def int iterations=sp.flag(o,"shadow",false) ? 4 : 1
   for j in range(iterations) {
      def f64 start=_rem(p-_pi()/12.0*float(j),_pi())
      def f64 height=_gravity(sin(_rem(start,_pi())))*r*0.6
      sp.dot(c,0.0,0.0,height,sp.fade(ink,1.0-0.15*float(j)))
   }
   for j in range(2) {
      def f64 start=_rem(p-_pi()*float(j),_pi())
      def f64 b=mode!=0 ? start+_spring(sin(_rem(start+float(j)*_pi()*0.25,_pi())),1.0,0.0) : start
      def f64 rr=(_gravity(sin(_rem(start,_pi())))*0.3+0.7)*r
      _arc_samples(c,rr,b+_pi()*float(j),_pi()*0.5/float(n),n,th,ink)
   }
}

fn _ang_triple(dict c,dict o,f64 r,f64 th,f64 p,int ink,int bg,int alt,int n) {
   def f64 r1=max(0.0,sp.num(o,"radius1",r)),r2=max(0.0,sp.num(o,"radius2",r*0.8125)),r3=max(0.0,sp.num(o,"radius3",r*0.625))
   def f64 step=sp.num(o,"angle",_pi())/float(n)
   _arc_samples(c,r1,p,step,n,th,sp.ink(o,"c1",ink))
   _arc_samples(c,r2,-p*1.2,-step,n,th,sp.ink(o,"c2",bg))
   _arc_samples(c,r3,p*0.9,step,n,th,sp.ink(o,"c3",alt))
}

fn _ang_eclipse(dict c,dict o,f64 r,f64 th,f64 p,int ink,int n) {
   def f64 step=sp.num(o,"angle",_pi())/float(n)
   for i in range(n) {
      _segment(c,r,p+float(i)*step,p+float(i+1)*step,th*float(i)/float(n),ink)
   }
}

fn _ing_yang(dict c,dict o,f64 r,f64 th,f64 p,f64 seconds,int ink,int alt,int mode,int n) {
   def f64 delta=sp.num(o,"yang_detlta_r",0.0)
   def f64 step=sp.num(o,"angle",_pi()*0.7)/float(n)
   def f64 sy=p+seconds*(delta>0.0 ? clamp(delta*0.5,0.5,2.0) : 0.0)
   def int ci=sp.ink(o,"colorI",ink),cy=sp.ink(o,"colorY",alt)
   for i in range(n) {
      def f64 ab=sp.ease(mode,[p+float(i)*_pi()*0.5/float(n),_pi(),1.0,0.0])
      _segment(c,r,p+ab+float(i)*step,p+ab+float(i+1)*step,th*float(i)/float(n),ci)
   }
   def f64 ab=sp.ease(mode,[p+_pi()*0.5,_pi(),1.0,0.0])
   _ball(c,r,p+ab+float(n)*step,th*0.5,ci)
   def f64 reverse=sp.flag(o,"reverse",false) ? -1.0 : 1.0
   def f64 yr=r-delta
   for i in range(n) {
      def f64 ae=sp.ease(mode,[p+float(i)*_pi()*0.5/float(n),_pi(),1.0,0.0])
      _segment(c,yr,(sy-ae+_pi()+float(i)*step)*reverse,(sy-ae+_pi()+float(i+1)*step)*reverse,th*float(i)/float(n),cy)
   }
   _ball(c,yr,(sy-ab+_pi()+float(n)*step)*reverse,th*0.5,cy)
}

fn _gooey_balls(dict c,f64 r,f64 p,int ink,int mode) {
   def f64 start=_rem(p,_pi())
   def f64 a=mode!=0 ? _spring(sin(start),1.0,0.0) : start
   def f64 r1=(0.4+0.3*sin(a))*r,r2=r-r1
   sp.dot(c,-r+r1,0.0,r1,ink)
   sp.dot(c,-r+r1*1.2+r2,0.0,r2,ink)
}

fn _rotate_gooey_balls(dict c,dict o,f64 r,f64 th,f64 p,f64 seconds,int ink,int mode) {
   def f64 start=_rem(seconds,_pi()),rot=_rem(p,_tau())
   def int balls=sp.count(o,"balls",3,1,64)
   def f64 r1=(0.2+0.3*sin(start))*r
   ;; Upstream supplies only two ease args. Extra defaults give defined
   ;; spring/elastic results instead of out-of-bounds reads.
   def f64 roff=sp.ease(mode,[start,r,1.0,mode==6 ? 1.0 : 0.0])
   for i in range(balls+1) {
      _ball(c,r1+roff,rot+float(i)*_tau()/float(balls),th,ink)
   }
}

fn _herbert_balls(dict c,dict o,f64 r,f64 th,f64 p,int ink) {
   def int balls=sp.count(o,"balls",4,1,64)
   def f64 rot=_rem(p,_tau()),step=_tau()/float(balls)
   for i in range(balls) { _ball(c,r*0.3,rot+float(i)*step,th,ink) }
   for i in range(balls*2) { _ball(c,r*0.8,-rot+float(i)*step*0.5,th,ink) }
}

fn _herbert_balls_3d(dict c,f64 r,f64 th,f64 p,int ink) {
   def f64 rot=_rem(p,_tau())
   def list front=sp.polar(r*0.3,rot),back=sp.polar(r*0.3,rot+_pi())
   _ball(c,r*0.3,rot,th,ink)
   _ball(c,r*0.3,rot+_pi(),th*0.7,ink)
   mut list prior=[]
   for i in range(5) {
      def list pt=sp.polar(r*0.8,-rot+float(i)*_pi()*0.5)
      def f64 dx=float(pt[0])-float(front[0]),dy=float(pt[1])-float(front[1])
      def f64 size=sqrt(dx*dx+dy*dy)/max(0.001,r)*th
      sp.dot(c,float(pt[0]),float(pt[1]),size,ink)
      _stroke(c,pt,back,max(th*0.5,1.0),sp.fade(ink,0.5))
      if i>0 { _stroke(c,pt,prior,max(th*0.5,1.0),ink) }
      _stroke(c,pt,front,max(th*0.5,1.0),ink)
      prior=pt
   }
}

fn _rotate_triangles(dict c,dict o,f64 r,f64 th,f64 p,f64 seconds,int ink,int mode) {
   def f64 start=_rem(seconds,_pi()),rot=_rem(p,_tau()),rr=r/2.5+th
   def int tris=sp.count(o,"tris",3,1,64)
   for i in range(tris+1) {
      def f64 ab=sp.ease(mode,[start+float(i)*_pi()*0.5/float(tris),_pi(),1.0,0.0])
      def f64 a=rot+ab+float(i)*_tau()/float(tris)
      def list pt=sp.polar(rr,a)
      sp.poly(c,_polygon(rr,-a,3,float(pt[0]),float(pt[1])),ink)
   }
}

@noinline
@effects(all)
fn _rotate_shapes(dict c,dict o,f64 r,f64 th,f64 p,int ink) {
   def int shapes=sp.count(o,"shapes",4,1,64),pnt=sp.count(o,"pnt",4,3,32)
   def f64 rot=_rem(p,_tau()),rr=r/2.5+th
   mut int divisor=pnt
   if pnt%2!=0 { divisor=pnt-1 }
   def f64 denom=float(divisor)
   def f64 begin=-_pi()/denom
   for i in range(shapes+1) {
      def f64 a=rot+float(i)*_tau()/float(shapes)
      def list pt=sp.polar(rr,a)
      sp.poly(c,_polygon(rr,begin,pnt,float(pt[0]),float(pt[1])),ink)
   }
}

fn _sin_squares(dict c,f64 r,f64 th,f64 p,f64 seconds,int ink,int mode) {
   def f64 start=_rem(seconds,_pi()),rot=_rem(p,_tau()),rr=r/2.5+th
   mut f64 off=max(sin(start)-0.5,0.0)*r*0.4
   if mode==1 { off=_quad(off) }
   elif mode==2 { off=_expo(off)*r*0.3 }
   for i in range(5) {
      def f64 a=rot+float(i)*_pi()*0.5
      def list pt=sp.polar(rr+off,a)
      sp.poly(c,_polygon(rr,a-_pi()*0.5,4,float(pt[0]),float(pt[1])),ink)
   }
}

fn _moon_line(dict c,dict o,f64 r,f64 th,f64 p,int ink,int bg,int n) {
   def f64 angle=sp.num(o,"angle",_pi()),step=angle*0.5/float(n)
   sp.dot(c,0.0,0.0,r,bg)
   ;; The upstream draws its descending half twice, with the ascending half
   ;; in between. Preserve the draw order (important for translucent ink).
   for i in range(n) {
      _segment(c,r,p+float(n+i)*step,p+float(n+i+1)*step,th-th*float(i)/float(n),ink)
   }
   for i in range(n) {
      _segment(c,r,p+float(i)*step,p+float(i+1)*step,th*float(i)/float(n),ink)
   }
   for i in range(n) {
      _segment(c,r,p+float(n+i)*step,p+float(n+i+1)*step,th-th*float(i)/float(n),ink)
   }
   def f64 bstep=(_tau()-angle)/float(n)
   for i in range(n) {
      _segment(c,r,p+angle+float(i)*bstep,p+angle+float(i+1)*bstep,1.0,ink)
   }
}

fn _circle_drop(dict c,dict o,f64 r,f64 th,f64 p,int ink,int bg,int n) {
   def f64 drop=max(0.0,sp.num(o,"thickness_drop",th*2.666666666666667))
   def f64 step=sp.num(o,"angle",_pi())/float(n)
   for i in range(n) {
      def f64 rr=r-th*0.5-drop*float(i)/float(n)
      _segment(c,rr,p+float(i)*step,p+float(i+1)*step,drop*2.0*float(i)/float(n),ink)
   }
   _ball(c,r-th*0.5-drop,p+float(n)*step,drop,ink)
   sp.ring(c,0.0,0.0,r,th,bg)
}

fn _surrounded(dict c,f64 r,f64 th,f64 p,int ink,int bg) {
   def f64 k=(sin(p)+1.0)*0.5
   sp.dot(c,0.0,0.0,th,bg)
   sp.dot(c,0.0,0.0,th,sp.fade(ink,max(0.1,min(k,1.0))))
   def f64 q=(sin(p*1.6)+1.0)*0.5
   sp.ring(c,0.0,0.0,r,th,bg)
   sp.ring(c,0.0,0.0,r,th,sp.fade(ink,1.0-max(0.1,min(q,1.0))))
}

fn _wifi(dict c,dict o,f64 r,f64 th,f64 p,int ink,int bg) {
   def f64 ca=sp.num(o,"cangle",0.0),start=-ca-_pi()*0.75
   def f64 x=sin(ca)*r,y=cos(ca)*r
   def int dots=sp.count(o,"dots",3,1,64)
   def f64 k=(sin(p)+1.0)*0.5
   sp.dot(c,x,y,th,bg)
   sp.dot(c,x,y,th,sp.fade(ink,max(0.1,min(k,1.0))))
   def f64 interval=r*1.4/float(dots)
   for i in range(dots) {
      def f64 rr=1.5*float(i+1)*interval
      def f64 q=(sin(p-float(i+1)*_pi()/float(dots))+1.0)*0.5
      sp.arc(c,x,y,rr,start,start+_pi()*0.5,th,bg)
      sp.arc(c,x,y,rr,start,start+_pi()*0.5,th,sp.fade(ink,max(0.1,min(q,1.0))))
   }
}

fn _triangles_selector(dict c,dict o,f64 r,f64 th,f64 p,int ink,int bg) {
   def f64 dr=max(0.0,r-th-3.0),k=(sin(p)+1.0)*0.5
   sp.dot(c,0.0,0.0,dr,bg)
   sp.dot(c,0.0,0.0,dr,sp.fade(ink,max(0.1,min(k,1.0))))
   def int requested=sp.count(o,"bars",8,1,128),bars=min(requested,32)
   def f64 step=_tau()/float(requested),offset=step*0.3,start=p-_rem(p,step)
   def f64 rmin=max(0.0,r-th)
   for j in range(2) {
      for i in range(bars+1) {
         def f64 a=(j==0 ? 0.0 : start)+float(i)*step
         def f64 left=a-offset,right=a+offset
         def int col=sp.fade(bg,j==0 ? 0.1 : max(0.0,float(i)/float(bars)-0.5))
         sp.poly(c,[sp.polar(rmin,left),sp.polar(r,left),sp.polar(r,right),sp.polar(rmin,right)],col)
      }
   }
}

@effects(all)
fn _leaf_color(dict o,int i) int {
   ;; Native callers may provide a palette instead of an ImColor callback.
   ;; An explicit callable follows the upstream zero-based leaf index.
   def any raw=o.get("leaf_color",nil)
   if is_list(raw) {
      def list colors=raw
      if colors.len>0 {
         def dict item={"color":colors[i%colors.len]}
         return sp.ink(item,"color",sp.hsv(float(i)*0.25,0.8,0.8))
      }
   }
   ;; A raw function pointer is a trusted caller-supplied Ny fnptr, as
   ;; elsewhere in the toolkit. Do not interpret heap objects as code.
   if type(raw)=="ptr" && raw {
      def fnptr color_fn=raw
      def any value=color_fn(i)
      return sp.ink({"color":value},"color",sp.hsv(float(i)*0.25,0.8,0.8))
   }
   if raw!=nil && is_int(raw) { return int(raw) }
   ;; Default matches the reference demo's leaf color generator.
   sp.hsv(float(i)*0.25,0.8,0.8)
}

fn _camera(dict c,dict o,f64 r,f64 th,f64 p,int mode) {
   mut f64 start=p,width=th
   if mode==1 {
      start+=_quad(sin(_rem(start,_pi())))
      width+=_quad(sin(_rem(start,_pi())))*width*0.5
   }
   def int requested=sp.count(o,"bars",8,1,128),bars=min(requested,32)
   def f64 step=_tau()/float(requested),offset=step*0.3
   def f64 rmin=r-width-1.0
   for i in range(bars+1) {
      def f64 a=start+float(i)*step,left=a-offset,right=a+offset
      def list points=[sp.polar(r,left-0.1),sp.polar(r,right+0.15),sp.polar(rmin,right-0.91)]
      def int leaf=_leaf_color(o,i)
      sp.poly(c,points,leaf)
   }
}

fn _flowing_gradient(dict c,dict o,f64 r,f64 th,f64 p,int ink,int bg,int n) {
   def f64 step=sp.num(o,"angle",_pi())*0.5/float(n)
   sp.ring(c,0.0,0.0,r,th,bg)
   for i in range(n) {
      _segment(c,r,p+float(i)*step,p+float(i+1)*step,th,sp.fade(ink,float(i)/float(n)))
   }
   for i in range(n) {
      _segment(c,r,p+float(n+i)*step,p+float(n+i+1)*step,th,sp.fade(ink,1.0-float(i)/float(n)))
   }
}

fn _rotate_segments(dict c,dict o,f64 r,f64 th,f64 p,int ink,int mode,int n) {
   def f64 start=mode==1 ? p+_quad(sin(_rem(p,_pi()))) : p
   def int arcs=sp.count(o,"arcs",4,1,64),layers=sp.count(o,"layers",1,1,32)
   def f64 span=_tau()/float(arcs),step=span/float(n)
   for layer in range(layers) {
      def f64 rr=r-float(layer)*(th+1.0)
      if rr<=0.0 { break }
      def f64 rev=layer%2==1 ? -1.0 : 1.0
      for i in range(arcs) {
         def f64 a=(start*(1.0+0.1*float(layer))+span*float(i)+2.0*step)*rev
         _arc_samples(c,rr,a,step*rev,n-3,th,ink)
      }
   }
}

fn _infinity(f64 a,f64 r) list {
   def f64 s=sin(a),co=cos(a),den=1.0+s*s
   [r*co/den,r*s*co/den]
}

fn _lemniscate(dict c,dict o,f64 r,f64 th,f64 p,int ink,int n) {
   def f64 step=sp.num(o,"angle",_pi()*0.5)/float(n)
   for i in range(n) {
      def list a=_infinity(p+float(i)*step,r),b=_infinity(p+float(i+1)*step,r)
      _stroke(c,a,b,th*float(i)/float(n),ink)
   }
}

@effects(all)
fn render(str name,dict c,dict o) bool {
   def f64 r=float(c["radius"]),th=max(0.0,sp.num(o,"thickness",2.0))
   def f64 seconds=float(c["time"]),speed=sp.num(o,"speed",2.8),p=seconds*speed
   def int ink=sp.ink(o,"color",int(c["color"])),bg=sp.ink(o,"bg",int(c["bg"])),alt=int(c["alt"])
   def int n=max(8,sp.segments(r)),mode=int(sp.num(o,"mode",0.0))
   if name=="SpinnerSquareLoading" { _square_loading(c,r,th,p,ink) }
   elif name=="SpinnerFilledArcFade" { _filled_arc_fade(c,o,r,p,ink,mode,n) }
   elif name=="SpinnerPointsRoller" { _points_roller(c,o,r,th,p,speed,ink) }
   elif name=="SpinnerPointsArcBounce" { _points_arc_bounce(c,o,r,th,p,ink) }
   elif name=="SpinnerFilledArcColor" { _filled_arc_color(c,o,r,p,ink,bg) }
   elif name=="SpinnerFilledArcRing" { _filled_arc_ring(c,o,r,th,p,ink,bg) }
   elif name=="SpinnerArcWedges" { _arc_wedges(c,o,r,p,ink,mode) }
   elif name=="SpinnerTwinBall" { _twin_ball(c,o,r,th,p,ink,bg,mode) }
   elif name=="SpinnerSolarBalls" { _solar_balls(c,o,r,th,p,ink,bg) }
   elif name=="SpinnerSolarScaleBalls" { _solar_scale_balls(c,o,r,th,p,ink) }
   elif name=="SpinnerSolarArcs" { _solar_arcs(c,o,r,th,p,ink,bg,n) }
   elif name=="SpinnerMovingArcs" { _moving_arcs(c,o,r,th,p,ink,n) }
   elif name=="SpinnerRainbowCircle" { _rainbow_circle(c,o,r,th,p,ink,n) }
   elif name=="SpinnerBounceBall" { _bounce_ball(c,o,r,th,p,seconds,ink) }
   elif name=="SpinnerPulsarBall" { _pulsar_ball(c,o,r,th,p,ink,mode,n) }
   elif name=="SpinnerAngTriple" { _ang_triple(c,o,r,th,p,ink,bg,alt,n) }
   elif name=="SpinnerAngEclipse" { _ang_eclipse(c,o,r,th,p,ink,n) }
   elif name=="SpinnerIngYang" { _ing_yang(c,o,r,th,p,seconds,ink,alt,mode,n) }
   elif name=="SpinnerGooeyBalls" { _gooey_balls(c,r,p,ink,mode) }
   elif name=="SpinnerRotateGooeyBalls" { _rotate_gooey_balls(c,o,r,th,p,seconds,ink,mode) }
   elif name=="SpinnerHerbertBalls" { _herbert_balls(c,o,r,th,p,ink) }
   elif name=="SpinnerHerbertBalls3D" { _herbert_balls_3d(c,r,th,p,ink) }
   elif name=="SpinnerRotateTriangles" { _rotate_triangles(c,o,r,th,p,seconds,ink,mode) }
   elif name=="SpinnerRotateShapes" { _rotate_shapes(c,o,r,th,p,ink) }
   elif name=="SpinnerSinSquares" { _sin_squares(c,r,th,p,seconds,ink,mode) }
   elif name=="SpinnerMoonLine" { _moon_line(c,o,r,th,p,ink,bg,n) }
   elif name=="SpinnerCircleDrop" { _circle_drop(c,o,r,th,p,ink,bg,n) }
   elif name=="SpinnerSurroundedIndicator" { _surrounded(c,r,th,p,ink,bg) }
   elif name=="SpinnerWifiIndicator" { _wifi(c,o,r,th,p,ink,bg) }
   elif name=="SpinnerTrianglesSelector" { _triangles_selector(c,o,r,th,p,ink,bg) }
   elif name=="SpinnerCamera" { _camera(c,o,r,th,p,mode) }
   elif name=="SpinnerFlowingGradient" { _flowing_gradient(c,o,r,th,p,ink,bg,n) }
   elif name=="SpinnerRotateSegments" { _rotate_segments(c,o,r,th,p,ink,mode,n) }
   elif name=="SpinnerLemniscate" { _lemniscate(c,o,r,th,p,ink,n) }
   else { return false }
   true
}
