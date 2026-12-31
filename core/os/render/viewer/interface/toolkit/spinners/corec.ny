;; Native port of ImSpinner imspinner.h, definitions SpinnerRotateGear through
;; SpinnerDotRing, pinned revision 8a4e32433f4bfde358db761aec345823c342121c.
;; Copyright (c) 2021-2022 Dalerank, MIT; full license in the spinner notice.
;; Geometry is relative to the native widget center; shared paint owns clipping.
module core.os.render.viewer.interface.toolkit.spinners.corec(render)
use core
use core.math (PI,cos,sin,abs,min,max,clamp)
use core.os.render.viewer.interface.toolkit.spinners.paint as sp

fn _r(dict c) f64 { float(c["radius"]) }

fn _th(dict o) f64 { max(0.0,sp.num(o,"thickness",2.0)) }

fn _phase(dict c,dict o,f64 speed=2.8) f64 { float(c["time"])*sp.num(o,"speed",speed) }

fn _mode(dict o,int fallback=0) int { int(sp.num(o,"mode",float(fallback))) }

fn _n(f64 r) int { int(clamp(float(sp.segments(r)),4.0,128.0)) }

fn _alpha(int col) f64 { float((col>>24)&255)/255.0 }

fn _with_alpha(int col,f64 a) int { (col&0xffffff)|(int(clamp(a,0.0,1.0)*255.0+0.5)<<24) }

fn _hue(list hsv,f64 d) int { sp.hsv(sp.fract(float(hsv[0])+d),float(hsv[1]),float(hsv[2])) }

fn _dot_p(dict c,list p,f64 r,int col) { sp.dot(c,float(p[0]),float(p[1]),r,col) }

fn _line_p(dict c,list a,list b,f64 t,int col) { sp.line(c,float(a[0]),float(a[1]),float(b[0]),float(b[1]),t,col) }

fn _radial(dict c,f64 a,f64 lo,f64 hi,f64 t,int col) {
   _line_p(c,sp.polar(lo,a),sp.polar(hi,a),t,col)
}

fn _ellipse_p(f64 a,f64 b,f64 alpha,f64 theta,f64 x=0.0,f64 y=0.0) list {
   [a*cos(theta)*cos(alpha)+b*sin(theta)*sin(alpha)+x,
      b*sin(theta)*cos(alpha)-a*cos(theta)*sin(alpha)+y]
}

fn _ellipse(dict c,f64 a,f64 b,f64 alpha,f64 x,f64 y,int n,f64 t,int col) {
   mut list pts=[]
   for i in range(n) {
      pts=pts.append(_ellipse_p(a,b,alpha,2.0*PI*float(i)/float(n-1),x,y))
   }
   sp.path(c,pts,t,col)
}

fn _band_quad(dict c,f64 left,f64 right,f64 lo,f64 hi,int col) {
   sp.poly(c,[sp.polar(lo,left),sp.polar(hi,left),sp.polar(hi,right),sp.polar(lo,right)],col)
}

fn _phase_ellipse(dict c,f64 phase,f64 offset,f64 alpha,f64 x,f64 y,f64 r,int n,f64 t,int col) {
   ;; Both expanding/shrinking arcs use the original discrete sample gates.
   def f64 aoffset=sp.mod(offset,2.0*PI)
   def f64 lo=2.0*max(0.0,aoffset-PI)
   def f64 hi=2.0*min(aoffset,PI)
   mut list pts=[]
   for i in range(n+2) {
      def f64 theta=2.0*PI*float(i)/float(n)
      if theta<lo { continue }
      if theta>hi { break }
      pts=pts.append(_ellipse_p(r,r*0.25,alpha,phase+theta,x,y))
   }
   if pts.len>1 { sp.path(c,pts,t,col) }
}

;; 69. SpinnerRotateGear
fn _rotate_gear(dict c,dict o) {
   def f64 r=_r(c)
   def f64 t=_th(o)
   def f64 inner=max(0.0,r-t)
   def f64 phase=_phase(c,o)
   def int col=int(c["color"])
   def int pins=sp.count(o,"pins",12)
   sp.ring(c,0.0,0.0,inner,inner*0.5,col)
   for i in range(pins+1) { _radial(c,phase+2.0*PI*float(i)/float(pins),inner,r,t,col) }
}

;; 70. SpinnerRotateWheel
fn _rotate_wheel(dict c,dict o) {
   def f64 r=_r(c)
   def f64 inner=max(0.0,r-_th(o))
   def f64 phase=_phase(c,o)
   def f64 weight=max(r/8.0,3.0)
   def int bg=sp.ink(o,"bg_color",int(c["bg"]))
   def int col=int(c["color"])
   def int pins=sp.count(o,"pins",12)
   sp.ring(c,0.0,0.0,inner,weight,bg)
   for i in range(pins+1) { _radial(c,phase+2.0*PI*float(i)/float(pins),inner,r,weight,bg) }
   sp.ring(c,0.0,0.0,r,weight,col)
}

;; 71. SpinnerAtom
fn _atom(dict c,dict o) {
   def f64 r=_r(c)
   def f64 t=_th(o)
   def f64 phase=_phase(c,o)
   def int col=int(c["color"])
   def int count=sp.count(o,"elipses",3,1,3)
   def int n=_n(r)
   mut list points=[]
   for i in range(count) {
      def f64 alpha=PI*float(i)/float(count)
      _ellipse(c,r,r*0.5,alpha,0.0,0.0,n,t,col)
      points=points.append(_ellipse_p(r,r*0.5,alpha,sp.mod(phase*(1.0+0.1*float(i)),2.0*PI)))
   }
   def list palette=[0xff0000ff,0xff00ff00,0xffff0000]
   for i in range(count) { _dot_p(c,points[i],2.0*t,int(palette[i])) }
}

;; 72. SpinnerPatternRings
fn _pattern_rings(dict c,dict o) {
   def f64 r=_r(c)
   def f64 t=_th(o)
   def f64 phase=_phase(c,o)
   def int col=int(c["color"])
   def int count=sp.count(o,"elipses",3,1,32)
   def int n=_n(r)
   for i in range(count) {
      def f64 k=float(i)/float(count)
      def f64 y=r*0.5*sin(phase+PI*k)
      _ellipse(c,r,r*0.5,0.0,0.0,y,n,t,sp.fade(col,0.1+0.9*k))
   }
}

;; 73. SpinnerPatternEclipse
fn _pattern_eclipse(dict c,dict o) {
   def f64 r=_r(c)
   def f64 t=_th(o)
   def f64 phase=_phase(c,o)
   def int col=int(c["color"])
   def int count=sp.count(o,"elipses",3,1,32)
   def f64 da=sp.num(o,"delta_a",2.0)
   def f64 delta_a=da<0.0 ? -max(0.05,abs(da)) : max(0.05,da)
   def f64 delta_y=sp.num(o,"delta_y",0.0)
   def int n=_n(r)
   for i in range(count) {
      def f64 k=float(i)/float(count)
      def f64 h=float(i+1)/float(count)
      def f64 a=phase+float(i)*PI*0.5/float(count)
      def f64 offset=r*(1.0-h)
      _ellipse(c,r*h,r*h/delta_a,0.0,offset*cos(a),offset*sin(a)/delta_a+k*delta_y*r,n,t,sp.fade(col,0.3+0.7*k))
   }
}

;; 74. SpinnerPatternSphere
fn _pattern_sphere(dict c,dict o) {
   def f64 r=max(0.001,_r(c))
   def f64 t=_th(o)
   def f64 height=max(0.001,2.0*r)
   def f64 phase=sp.mod(_phase(c,o)*3.0,height)
   def int col=int(c["color"])
   def int count=sp.count(o,"elipses",3,1,32)
   def int n=_n(r)
   for i in range(count) {
      def f64 offset=sp.mod(phase+float(i)*height/float(count),height)
      def f64 a=1.0-abs(offset-r)/r
      def f64 rr=sin(offset/height*PI)*r
      _ellipse(c,rr,rr*0.25,0.0,0.0,offset-r,n,t,sp.fade(col,a))
   }
}

;; 75. SpinnerRingSynchronous
fn _ring_synchronous(dict c,dict o) {
   def f64 r=_r(c)
   def f64 t=_th(o)
   def f64 phase=sp.mod(_phase(c,o),2.0*PI)
   def f64 seconds=float(c["time"])
   def int col=int(c["color"])
   def int count=sp.count(o,"elipses",3,1,32)
   def int n=_n(r)*4
   for i in range(count) {
      def f64 y=float(i)*1.4*r/float(count)+0.3*r-r
      def f64 rr=r*sin(float(i+1)*PI/float(count+1))
      _phase_ellipse(c,phase,seconds,0.0,0.0,y,rr,n,t,col)
   }
}

;; 76. SpinnerRingWatermarks
fn _ring_watermarks(dict c,dict o) {
   def f64 r=_r(c)
   def f64 t=_th(o)
   def f64 phase=_phase(c,o)
   def int col=int(c["color"])
   def int count=sp.count(o,"elipses",3,1,32)
   def int n=_n(r)*4
   for i in range(count) {
      def f64 y=float(i)*1.4*r/float(count)+0.3*r-r
      def f64 x= -float(i)*r/float(count)
      def f64 a=phase+float(i)*PI/float(2*count)
      _phase_ellipse(c,a,a,-PI*0.25,x,y,r,n,t,col)
   }
}

;; 77. SpinnerRotatedAtom
fn _rotated_atom(dict c,dict o) {
   def f64 r=_r(c)
   def f64 t=_th(o)
   def f64 phase=_phase(c,o)
   def int col=int(c["color"])
   def int count=sp.count(o,"elipses",3,1,32)
   def int n=_n(r)
   def f64 h=sp.ease(_mode(o),[phase,r])
   for i in range(count) {
      def f64 alpha=sp.mod(phase+PI*float(i)/float(count),PI)
      mut list pts=[]
      for j in range(n) {
         def f64 a=2.0*PI*float(j)/float(n)
         pts=pts.append([(r+h)*cos(a)*cos(alpha)+r*0.5*sin(a)*sin(alpha),
               (r*0.5+h)*sin(a)*cos(alpha)-r*cos(a)*sin(alpha)])
      }
      sp.path(c,pts,t,col,true)
   }
}

;; The shared movement cases below are the identical formulas in the two
;; upstream rainbow definitions. Their phase, radii, modes and primitives differ.
fn _rainbow_motion(f64 a,f64 r,f64 phase,int mode) list {
   def f64 x=cos(a)*r
   def f64 y=sin(a)*r
   if mode==1 { return [x,y+sin(a*8.0)*r*0.15] }
   if mode==2 {
      def f64 pulse=0.8+0.2*sin(phase*2.0)
      return [x*pulse,y*pulse]
   }
   if mode==3 { return [0.7*x+0.1*r*cos(7.0/3.0*a),0.7*y-0.1*r*sin(7.0/3.0*a)] }
   if mode==4 {
      def f64 den=1.0+sin(a)*sin(a)
      return [x/den,y*cos(a)/den]
   }
   if mode==5 {
      def f64 zig=sin(a*8.0)>0.0 ? r*0.3 : -r*0.3
      return [x+zig*cos(a+PI*0.5),y+zig*sin(a+PI*0.5)]
   }
   if mode==6 {
      def f64 rr=r*(1.0+sin(a*3.0)*0.3)
      return sp.polar(rr,a)
   }
   if mode==7 {
      def f64 k=sp.mod(a,2.0*PI)/(2.0*PI)
      if k<0.25 { return [r,(k*4.0-0.5)*2.0*r] }
      if k<0.5 { return [(0.75-k*4.0)*2.0*r,r] }
      if k<0.75 { return [-r,(1.25-k*4.0)*2.0*r] }
      return [(k*4.0-1.75)*2.0*r,-r]
   }
   if mode==8 { return [x,y+sin(a*4.0)*r*0.2] }
   [x,y]
}

;; 78. SpinnerRainbowBalls
fn _rainbow_balls(dict c,dict o) {
   def f64 r=_r(c)
   def f64 t=_th(o)
   def f64 phase=_phase(c,o)
   def f64 start=sp.mod(phase*3.0,PI)
   def f64 colorback=0.3+0.2*sin(phase)
   def f64 rstart=sp.mod(phase,2.0*PI)
   def f64 radius1=(0.7+0.2*sin(start))*r
   def int col=int(c["color"])
   def bool rainbow=_alpha(col)<1.0
   def list hsv=sp.rgb_hsv(col)
   def int balls=sp.count(o,"balls",5,1,64)
   def int rings=sp.count(o,"rings",1,1,16)
   def int mode=_mode(o)
   def int motion=int(sp.num(o,"mx",1.0))
   for j in range(rings) {
      def f64 rr=radius1*float(j+1)/float(rings)
      def f64 ring_angle=2.0*PI*float(j)/float(rings)
      def f64 rb=rr+sp.ease(mode,[start,rr])
      for i in range(balls) {
         def f64 a=rstart+2.0*PI*float(i)/float(balls)+ring_angle
         def int ink=rainbow ? _hue(hsv,float(i)/float(balls)+colorback) : col
         _dot_p(c,_rainbow_motion(a,rb,start,motion),t,ink)
      }
   }
}

;; 79. SpinnerRainbowShot
fn _rainbow_shot(dict c,dict o) {
   def f64 r=_r(c)
   def f64 t=_th(o)
   def f64 phase=_phase(c,o)
   def f64 start=sp.mod(phase*3.0,2.0*PI)
   def f64 colorback=0.3+0.2*sin(phase)
   def int col=int(c["color"])
   def bool rainbow=_alpha(col)<1.0
   def list hsv=sp.rgb_hsv(col)
   def int balls=sp.count(o,"balls",5,1,64)
   def int mode=_mode(o)
   for i in range(balls+1) {
      def f64 a=2.0*PI*float(i)/float(balls)
      def f64 rr=min(r*max(0.2,1.0-sin(start-PI*0.5+a)),r)
      def int ink=rainbow ? _hue(hsv,float(i)/float(balls)+colorback) : col
      def int motion=mode==1 ? 8 : mode>=2 && mode<=6 ? mode : 0
      _line_p(c,[0.0,0.0],_rainbow_motion(a,rr,start,motion),t,ink)
   }
}

;; 80. SpinnerSpiral
fn _spiral(dict c,dict o) {
   def f64 r=_r(c)
   def f64 phase=sp.mod(_phase(c,o),2.0*PI)
   def int n=_n(r)
   def f64 step=r/float(n)
   def int arcs=sp.count(o,"arcs",4,1,16)
   mut list pts=[[0.0,0.0]]
   for i in range(n*arcs) {
      def f64 a=2.0*PI*float(i)/float(n)
      pts=pts.append(sp.polar(step+step*a,phase+a))
   }
   sp.path(c,pts,_th(o),int(c["color"]))
}

;; 81. SpinnerSpiralEye
fn _spiral_eye(dict c,dict o) {
   def f64 r=_r(c)
   def f64 phase=sp.mod(_phase(c,o),2.0*PI)
   def int base_n=_n(r)
   def int n=base_n*4
   def f64 step=r*3.0/float(base_n)
   def f64 t=_th(o)
   def int col=int(c["color"])
   for side in [1.0,-1.0] {
      for i in range(n) {
         def f64 a=2.0*PI*float(i)/float(n)
         _dot_p(c,sp.polar(step+step*a,(phase+a)*float(side)),t,col)
      }
   }
}

fn _block_positions() list { [[0,0],[1,0],[2,0],[2,1],[2,2],[1,2],[0,2],[0,1]] }

fn _block(dict c,list p,f64 x,f64 y,f64 offset,f64 side,int col) {
   def f64 px=x+float(p[0])*offset
   def f64 py=y+float(p[1])*offset
   sp.rect(c,px,py,px+side,py+side,col)
}

;; 82. SpinnerBlocks
fn _blocks(dict c,dict o) {
   def f64 r=_r(c)
   def f64 t=_th(o)
   def f64 offset=2.0*r/3.0
   def int phase=int(sp.mod(_phase(c,o),8.0))
   def int col=int(c["color"])
   def int bg=int(c["bg"])
   def list pos=_block_positions()
   for i in range(8) { _block(c,pos[i],-r,-r,offset,t,int(i)==phase ? col : bg) }
}

;; 83. SpinnerTwinBlocks
fn _twin_blocks(dict c,dict o) {
   def f64 r=_r(c)
   def f64 t=_th(o)
   def f64 offset=2.0*r/3.0
   def f64 phase=_phase(c,o)
   def int first=int(sp.mod(phase,8.0))
   def int second=int(sp.mod(phase*1.1,8.0))
   def int col=int(c["color"])
   def int bg=int(c["bg"])
   def list pos=_block_positions()
   for i in range(8) { _block(c,pos[i],-r-offset*0.5,-r-offset*0.5,offset,t,int(i)==first ? col : bg) }
   for i in range(8) { _block(c,pos[i],-r+offset*0.5,-r+offset*0.5,offset,t,7-int(i)==second ? col : bg) }
}

;; 84. SpinnerScaleBlocks
fn _scale_blocks(dict c,dict o) {
   def f64 r=_r(c)
   def f64 t=_th(o)
   def f64 phase=_phase(c,o)
   def f64 offset=2.0*r/3.0
   def int mode=_mode(o)
   def list hsv=sp.rgb_hsv(int(c["color"]))
   def list coeff=[0.1,0.15,0.17,0.25,0.6,0.15,0.1,0.12,0.22]
   for i in range(9) {
      def int k=int(i)
      def f64 x= -r+float(k%3)*offset
      def f64 y= -r+float(int(k/3))*offset
      def f64 s=sin(phase*float(coeff[k]))
      def int col=_hue(hsv,float(k)*0.1)
      if mode!=0 { sp.dot(c,x,y,max(1.0,(0.1+0.4*s)*t),col) }
      else {
         def f64 side=(0.8+0.4*s)*t
         sp.rect(c,x,y,x+side,y+side,col)
      }
   }
}

;; 85. SpinnerScaleSquares (the upstream parameter is spelled "thikness").
fn _scale_squares(dict c,dict o) {
   def f64 r=_r(c)
   def f64 halfside=max(0.0,sp.num(o,"thikness",_th(o)))*0.5
   def f64 phase=_phase(c,o)
   def f64 offset=2.0*r/3.0
   def list hsv=sp.rgb_hsv(int(c["color"]))
   def list pos=[[0,0],[1,0],[0,1],[2,0],[1,1],[0,2],[2,1],[1,2],[2,2]]
   def list offsets=[0.0,0.8,0.8,1.6,1.6,1.6,2.4,2.4,3.2]
   for i in range(9) {
      def list p=pos[i]
      def f64 d=float(offsets[i])
      def f64 x= -r+halfside+float(p[0])*offset
      def f64 y= -r+halfside+float(p[1])*offset
      def f64 side=clamp(0.6+0.5*sin(-phase+d),0.1,1.0)*halfside
      sp.rect(c,x-side,y-side,x+side,y+side,_hue(hsv,d))
   }
}

;; 86. SpinnerSquishSquare
fn _squish_square(dict c,dict o) {
   def f64 r=_r(c)
   def f64 start=sp.mod(_phase(c,o),2.0*PI)
   def f64 side=abs(sin(-start)*r)
   def int col=int(c["color"])
   ;; Normalize reversed corners in the original negative half-cycle.
   if (start>PI && start<PI*1.5) || (start>=PI*0.5 && start<=PI) {
      sp.rect(c,-side,-r,side,r,col)
   } else { sp.rect(c,-r,-side,r,side,col) }
}

;; 87. SpinnerArcPolarFade
fn _arc_polar_fade(dict c,dict o) {
   def f64 r=_r(c)
   def f64 phase=_phase(c,o)
   def int col=int(c["color"])
   def int mode=_mode(o)
   def int arcs=sp.count(o,"arcs",4,1,64)
   def int n=_n(r)
   def f64 step=2.0*PI/float(arcs)
   def list coef0=[0.15,0.033,0.017,0.037,0.25,0.11]
   def list coef2=[0.1,0.8,0.6,0.4,0.3,0.2]
   for i in range(arcs) {
      def int k=int(i)%6
      def f64 start=step*float(i)-PI*0.75
      def f64 h=0.6+0.3*sin(phase*float(coef2[k])*2.0+2.0*float(coef0[k]))
      ;; Upstream adds the ease result to alpha after multiplying source alpha.
      def int ink=_with_alpha(col,_alpha(col)*h+sp.ease(mode,[h,step]))
      sp.sector(c,0.0,0.0,r,start,start+step+step/float(n),ink)
   }
}

;; 88. SpinnerArcPolarRadius (upstream mode is declared but unused).
fn _arc_polar_radius(dict c,dict o) {
   def f64 r=_r(c)
   def f64 phase=_phase(c,o)
   def int arcs=sp.count(o,"arcs",4,1,64)
   def int n=_n(r)
   def f64 step=2.0*PI/float(arcs)
   def list hsv=sp.rgb_hsv(int(c["color"]))
   def list coef0=[0.15,0.033,0.017,0.037,0.25,0.11]
   def list coef2=[0.41,0.8,0.6,0.4,0.3,0.2]
   for i in range(arcs) {
      def int k=int(i)%6
      def f64 start=step*float(i)-PI*0.75
      def f64 rr=r*(0.6+0.3*sin(phase*float(coef2[k])*2.0+2.0*float(coef0[k])))
      sp.sector(c,0.0,0.0,rr,start,start+step+step/float(n),_hue(hsv,float(i)*0.31))
   }
}

fn _caleidoscope_band(dict c,f64 r,f64 t,f64 phase,int arcs,list hsv) {
   if r<=0.0 { return }
   def f64 step=2.0*PI/float(arcs)
   def f64 halfspan=step*0.3
   for i in range(arcs+1) {
      def f64 a=phase+float(i)*step
      _band_quad(c,a-halfspan,a+halfspan,max(0.0,r-t),r,_hue(hsv,float(i)*0.31))
   }
}

;; 89. SpinnerCaleidoscope
fn _caleidoscope(dict c,dict o) {
   def f64 r=_r(c)
   def f64 t=_th(o)
   def f64 phase=_phase(c,o)
   def int arcs=sp.count(o,"arcs",6,1,32)
   def f64 start=phase-sp.mod(phase,2.0*PI/float(arcs))
   def int col=int(c["color"])
   def list hsv=sp.rgb_hsv(col)
   def int mode=_mode(o)
   _caleidoscope_band(c,r,t,start,arcs,hsv)
   if mode==0 { _caleidoscope_band(c,r-t-2.0,t,-start*0.78,arcs,hsv) }
   elif mode==1 {
      def f64 a=clamp((sin(phase)+1.0)*0.5,0.1,1.0)
      sp.dot(c,0.0,0.0,max(0.0,r-t-3.0),_with_alpha(col,a))
   }
}

;; 90. SpinnerSineArcs
fn _sine_arcs(dict c,dict o) {
   def f64 r=_r(c)
   def f64 start=sp.mod(_phase(c,o),2.0*PI)
   def f64 length=sp.mod(start,PI)
   def f64 dangle=sin(length)*PI*0.35
   def int n=_n(r)
   def f64 step=PI/float(n)
   def f64 t=_th(o)
   def int col=int(c["color"])
   for side in [1.0,-1.0] {
      mut list pts=[]
      for i in range(n) {
         mut f64 a=start+float(i)*step
         if sin(a)<0.0 { a= -a }
         pts=pts.append([cos(a)*r,float(side)*sin(a)*r])
         if float(i+1)*step>dangle { break }
      }
      if pts.len>1 { sp.path(c,pts,t,col) }
   }
}

;; 91. SpinnerTrianglesShift
fn _triangles_shift(dict c,dict o) {
   def f64 r=_r(c)
   def f64 t=_th(o)
   def int bg=int(c["bg"])
   def int bars=sp.count(o,"bars",8,1,32)
   def f64 step=2.0*PI/float(bars)
   def f64 phase=_phase(c,o)
   def f64 start=phase-sp.mod(phase,step)
   def f64 inner=max(0.0,r-t)
   for i in range(bars) {
      def f64 a=start+float(i)*step
      def f64 k=1.0-clamp(abs(a-PI*0.5-phase),0.0,PI*0.5)/(PI*0.5)
      def f64 rmul=max(0.5,k*1.5)
      def int ink=_with_alpha(bg,max(k,0.1))
      _band_quad(c,a-step*0.3,a+step*0.3,max(inner*rmul,inner),max(r*rmul,r),ink)
   }
}

;; 92. SpinnerPointsShift
fn _points_shift(dict c,dict o) {
   def f64 r=_r(c)
   def f64 t=_th(o)
   def int bg=int(c["bg"])
   def int bars=sp.count(o,"bars",8,1,32)
   def f64 step=2.0*PI/float(bars)
   def f64 phase=_phase(c,o)
   def f64 start=phase-sp.mod(phase,step)
   for i in range(bars) {
      def f64 a=start+float(i)*step
      def f64 k=1.0-clamp(abs(a-PI*0.5-phase),0.0,PI*0.5)/(PI*0.5)
      def f64 rr=max(r*k*(1.0+sin(k*PI)),r)
      _dot_p(c,sp.polar(rr,a-step*0.3),t,_with_alpha(bg,max(k,0.1)))
   }
}

;; 93. SpinnerCircularPoints
fn _circular_points(dict c,dict o) {
   def f64 r=max(0.001,_r(c))
   def f64 t=_th(o)
   def f64 start=sp.mod(_phase(c,o,1.8),r)
   def int col=int(c["color"])
   def int lines=sp.count(o,"lines",8,1,128)
   for j in range(3) {
      def f64 rr=sp.mod(start+float(j)*r/3.0,r)
      def int ink=sp.fade(col,sin((r-rr)/r*PI))
      for i in range(lines) { _dot_p(c,sp.polar(rr,2.0*PI*float(i)/float(lines)),t,ink) }
   }
}

;; 94. SpinnerCurvedCircle
fn _curved_circle(dict c,dict o) {
   def f64 r=_r(c)
   def f64 start=sp.mod(_phase(c,o),2.0*PI)
   def f64 t=_th(o)
   def list hsv=sp.rgb_hsv(int(c["color"]))
   def int circles=sp.count(o,"circles",1,1,32)
   def int n=_n(r)
   for j in range(circles) {
      def f64 rr=r-(r*0.5/float(circles))*float(j)
      def f64 a=start*1.1*float(j+1)
      mut list pts=[]
      for i in range(n+1) {
         def f64 rp=rr*(1.0-0.2*float(int(i)%2))
         pts=pts.append(sp.polar(rp,a+2.0*PI*float(i)/float(n)))
      }
      sp.path(c,pts,t,_hue(hsv,float(j)/float(circles)))
   }
}

;; 95. SpinnerModCircle
fn _mod_circle(dict c,dict o) {
   def f64 r=_r(c)
   def f64 start=sp.mod(_phase(c,o),2.0*PI)
   def f64 t=_th(o)
   def int col=int(c["color"])
   def f64 ang_min=sp.num(o,"ang_min",1.0)
   def f64 ang_max=sp.num(o,"ang_max",1.0)
   mut list pts=[]
   for i in range(91) {
      def f64 a=float(i)/90.0*2.0*PI
      pts=pts.append([cos(a*ang_min)*r,sin(a*ang_max)*r])
   }
   sp.path(c,pts,t,col)
   def f64 a=start<PI ? start*2.0 : (2.0*PI-start)*2.0
   sp.dot(c,cos(a*ang_min)*r,sin(a*ang_max)*r,t*4.0,col)
}

;; 96. SpinnerRotateSegmentsPulsar
fn _rotate_segments_pulsar(dict c,dict o) {
   def f64 r=_r(c)
   def f64 phase=_phase(c,o)
   def f64 t=_th(o)
   def int col=int(c["color"])
   def int arcs=sp.count(o,"arcs",4,1,32)
   def int layers=sp.count(o,"layers",1,1,16)
   def int n=_n(r)
   def f64 step=2.0*PI/float(arcs)
   def f64 d=step/float(n)
   if n<5 { return }
   for j in range(layers) {
      def f64 k=sin(sp.mod(phase+float(j)*PI/float(2*layers),PI*0.5))
      def f64 opacity=k>0.5 ? 2.0-k*2.0 : _alpha(col)
      def int ink=sp.fade(col,opacity)
      def f64 start=phase*(1.0+0.1*float(j))
      for i in range(arcs) {
         def f64 a=start+float(i)*step
         sp.arc(c,0.0,0.0,r*k,a+2.0*d,a+float(n-2)*d,t,ink)
      }
   }
}

;; 97. SpinnerSplineAng (the pinned upstream background path is commented out).
fn _spline_ang(dict c,dict o) {
   def f64 phase=_phase(c,o)
   def f64 r=_r(c)*(_mode(o)==1 ? 0.8+cos(phase)*0.2 : 1.0)
   def f64 angle=sp.num(o,"angle",PI)
   def f64 b=sp.ease(4,[sin(phase*1.1)])*angle
   def int n=_n(_r(c))
   mut list pts=[]
   for i in range(n) {
      def f64 a=phase-b+float(i)*angle/float(n)
      pts=pts.append([sin(a)*r,cos(a)*r])
   }
   sp.path(c,pts,_th(o),int(c["color"]))
}

;; 98. SpinnerConicGrid
fn _conic_grid(dict c,dict o) {
   def f64 r=_r(c)
   def f64 gap=0.12*r
   def f64 dot_r=0.24*r
   def f64 phase=_phase(c,o,1.0)
   def int mode=_mode(o)
   def f64 a=sp.mod(phase,1.0)*PI*(mode==1 ? 2.0 : mode==2 ? -1.0 : 1.0)
   def int col=int(c["color"])
   def list tiles=[[[-r,-r],[-gap,-r],[-gap,-gap],[-r,-gap]],
      [[gap,-r],[r,-r],[r,-gap],[gap,-gap]],
      [[gap,gap],[r,gap],[r,r],[gap,r]],
      [[-r,gap],[-gap,gap],[-gap,r],[-r,r]]]
   for raw in tiles {
      def list tile=raw
      mut list pts=[]
      for point in tile {
         def list pt=point
         pts=pts.append(sp.rot(pt,a))
      }
      sp.poly(c,pts,col)
   }
   def list dots=[[0.0,-r+dot_r],[0.0,r-dot_r],[r-dot_r,0.0],[-r+dot_r,0.0],[0.0,0.0]]
   for p in dots { _dot_p(c,sp.rot(p,a),dot_r,col) }
}

;; 99. SpinnerArcArrow
fn _arc_arrow(dict c,dict o) {
   def f64 t=_th(o)
   def f64 r=max(0.0,_r(c)-t*0.5)
   def int mode=_mode(o)
   def int col=int(c["color"])
   def f64 phase=sp.mod(_phase(c,o,1.0),1.0)*2.0*PI*(mode==2 ? -1.0 : 1.0)
   def f64 a0= -PI*0.5+phase
   def f64 a1=a0+PI*1.5
   sp.arc(c,0.0,0.0,r,a0,a1,t,col)
   if mode!=1 {
      def f64 ca=cos(a1)
      def f64 sa=sin(a1)
      def f64 aw=t*1.3
      def f64 al=t*2.2
      def list tip=[ca*r-sa*al,sa*r+ca*al]
      sp.poly(c,[tip,sp.polar(r+aw,a1),sp.polar(r-aw,a1)],col)
   }
}

;; 100. SpinnerOrbitMoon (upstream signature palette is fixed).
fn _orbit_moon(dict c,dict o) {
   def f64 s=_r(c)/35.0
   def f64 phase=_phase(c,o,1.0)
   def f64 direction=_mode(o)==2 ? -1.0 : 1.0
   def f64 th=sp.mod(phase,1.0)*2.0*PI*direction
   def f64 ph=sp.mod(phase,0.5)*4.0*PI*direction
   def list planet=sp.rot([0.0,29.0*s],th)
   _dot_p(c,planet,6.0*s,0xff008000)
   sp.dot(c,0.0,0.0,8.0*s,0xff16a5ff)
   def list moon=sp.rot([0.0,-14.0*s],ph)
   _dot_p(c,sp.rot([float(moon[0]),29.0*s+float(moon[1])],th),4.0*s,0xffcccccc)
}

fn _conic_disk(dict c,f64 r,f64 phase) {
   def list cols=[0xff9bb025,0xff5533f0,0xff824b51,0xff16a5ff]
   for i in range(4) {
      def f64 a= -PI*0.5+phase+float(i)*PI*0.5
      sp.sector(c,0.0,0.0,r,a,a+PI*0.5,int(cols[i]))
   }
}

;; 101. SpinnerConicWheels (three different compounded angular rates).
fn _conic_wheels(dict c,dict o) {
   def f64 r=_r(c)
   def f64 phase=_phase(c,o,1.0)
   def f64 direction=_mode(o)==2 ? -1.0 : 1.0
   _conic_disk(c,r,sp.mod(phase,2.0)*PI*direction)
   _conic_disk(c,r*0.7,sp.mod(phase,1.0)*2.0*PI*direction)
   _conic_disk(c,r*0.5,sp.mod(phase,1.2)/1.2*2.0*PI*direction)
}

;; 102. SpinnerDotRing (fixed alternating signature colors).
fn _dot_ring(dict c,dict o) {
   def f64 t=_th(o)
   def f64 r=max(0.0,_r(c)-t)
   def f64 spin=sp.mod(_phase(c,o,1.0),2.0)*PI*(_mode(o)==2 ? 1.0 : -1.0)
   for i in range(12) {
      def f64 a= -PI*0.5+spin+float(i)*PI/6.0
      _dot_p(c,sp.polar(r,a),t,int(i)%2==0 ? 0xff824b51 : 0xffeeeeee)
   }
}

fn render(str name,dict c,dict o) bool {
   if name=="SpinnerRotateGear" { _rotate_gear(c,o) return true }
   if name=="SpinnerRotateWheel" { _rotate_wheel(c,o) return true }
   if name=="SpinnerAtom" { _atom(c,o) return true }
   if name=="SpinnerPatternRings" { _pattern_rings(c,o) return true }
   if name=="SpinnerPatternEclipse" { _pattern_eclipse(c,o) return true }
   if name=="SpinnerPatternSphere" { _pattern_sphere(c,o) return true }
   if name=="SpinnerRingSynchronous" { _ring_synchronous(c,o) return true }
   if name=="SpinnerRingWatermarks" { _ring_watermarks(c,o) return true }
   if name=="SpinnerRotatedAtom" { _rotated_atom(c,o) return true }
   if name=="SpinnerRainbowBalls" { _rainbow_balls(c,o) return true }
   if name=="SpinnerRainbowShot" { _rainbow_shot(c,o) return true }
   if name=="SpinnerSpiral" { _spiral(c,o) return true }
   if name=="SpinnerSpiralEye" { _spiral_eye(c,o) return true }
   if name=="SpinnerBlocks" { _blocks(c,o) return true }
   if name=="SpinnerTwinBlocks" { _twin_blocks(c,o) return true }
   if name=="SpinnerScaleBlocks" { _scale_blocks(c,o) return true }
   if name=="SpinnerScaleSquares" { _scale_squares(c,o) return true }
   if name=="SpinnerSquishSquare" { _squish_square(c,o) return true }
   if name=="SpinnerArcPolarFade" { _arc_polar_fade(c,o) return true }
   if name=="SpinnerArcPolarRadius" { _arc_polar_radius(c,o) return true }
   if name=="SpinnerCaleidoscope" { _caleidoscope(c,o) return true }
   if name=="SpinnerSineArcs" { _sine_arcs(c,o) return true }
   if name=="SpinnerTrianglesShift" { _triangles_shift(c,o) return true }
   if name=="SpinnerPointsShift" { _points_shift(c,o) return true }
   if name=="SpinnerCircularPoints" { _circular_points(c,o) return true }
   if name=="SpinnerCurvedCircle" { _curved_circle(c,o) return true }
   if name=="SpinnerModCircle" { _mod_circle(c,o) return true }
   if name=="SpinnerRotateSegmentsPulsar" { _rotate_segments_pulsar(c,o) return true }
   if name=="SpinnerSplineAng" { _spline_ang(c,o) return true }
   if name=="SpinnerConicGrid" { _conic_grid(c,o) return true }
   if name=="SpinnerArcArrow" { _arc_arrow(c,o) return true }
   if name=="SpinnerOrbitMoon" { _orbit_moon(c,o) return true }
   if name=="SpinnerConicWheels" { _conic_wheels(c,o) return true }
   if name=="SpinnerDotRing" { _dot_ring(c,o) return true }
   false
}
