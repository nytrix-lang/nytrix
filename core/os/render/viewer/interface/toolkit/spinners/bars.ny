;; Native ImSpinner bars family. Port of imspinner_bars.h, pinned upstream
;; revision 8a4e32433f4bfde358db761aec345823c342121c.
;; Copyright (c) Dalerank and ImSpinner contributors, MIT.
;; Full license is retained in the spinner notice. Native paint owns the
;; layout and clipping; the upstream ImGui frame-padding offsets are omitted.
module core.os.render.viewer.interface.toolkit.spinners.bars(render)
use core
use core.math (PI,sin,cos,abs,min,max,clamp)
use core.os.render.viewer.interface.toolkit.spinners.paint as sp

fn _r(dict c) f64 { max(0.001,float(c["radius"])) }

fn _th(dict o) f64 { max(0.001,sp.num(o,"thickness",2.0)) }

fn _phase(dict c,dict o,f64 fallback=1.0) f64 { float(c["time"])*sp.num(o,"speed",fallback) }

fn _mode(dict o) int { int(sp.num(o,"mode",0.0)) }

fn _n(f64 r) int { int(clamp(float(sp.segments(r)),4.0,128.0)) }

fn _alpha(int col) f64 { float((col>>24)&255)/255.0 }

fn _hue(list hsv,f64 d) int { sp.hsv(sp.fract(float(hsv[0])+d),float(hsv[1]),float(hsv[2])) }

;; The following helpers preserve the upstream keyframe interpolation and
;; geometric constructions used by the individual bar definitions.
fn _kf(list kt,list kv,int n,f64 t) f64 {
   if t<=float(kt[0]) { return float(kv[0]) }
   for i in range(n-1) {
      def f64 end=float(kt[i+1])
      if t<=end {
         def f64 start=float(kt[i])
         def f64 dt=end-start
         def f64 u=dt>0.0 ? (t-start)/dt : 0.0
         return sp.lerp(float(kv[i]),float(kv[i+1]),u)
      }
   }
   float(kv[n-1])
}

fn _anim(f64 t,int mode) f64 { mode==2 ? 1.0-t : t }

fn _choose(bool condition,list a,list b) list {
   if condition { return a }
   b
}

fn _v(dict c,f64 cx,f64 top,f64 bot,f64 hw,int col) {
   sp.rect(c,cx-hw,top,cx+hw,bot,col)
}

fn _capsule(dict c,f64 cx,f64 yc,f64 hh,f64 hw,int col) {
   sp.rect(c,cx-hw,yc-hh,cx+hw,yc+hh,col,hw)
}

fn _rect(dict c,list a,list b,int col,f64 round=0.0) {
   sp.rect(c,float(a[0]),float(a[1]),float(b[0]),float(b[1]),col,round)
}

fn _dot(dict c,list p,f64 r,int col,int segments=0) {
   ;; Shared paint chooses tessellation; the upstream circle count is not
   ;; an exposed option of any bar-family definition.
   sp.dot(c,float(p[0]),float(p[1]),r,col)
}

fn _box(dict c,f64 left,f64 top,f64 width,f64 height,f64 ax,f64 ay,f64 wf,f64 hf,int col) {
   def f64 bw=wf*width,bh=hf*height
   def f64 x= ax<=0.0 ? left : (ax>=1.0 ? left+width-bw : left+(width-bw)*0.5)
   def f64 y= ay<=0.0 ? top : (ay>=1.0 ? top+height-bh : top+(height-bh)*0.5)
   sp.rect(c,x,y,x+bw,y+bh,col)
}

fn _six(f64 left,f64 width,f64 top,f64 height,f64 hf,int col,dict c) {
   def list ax=[0.0,0.0,0.5,0.5,1.0,1.0]
   def list ay=[0.0,1.0,0.0,1.0,0.0,1.0]
   for i in range(6) { _box(c,left,top,width,height,float(ax[i]),float(ay[i]),0.2,hf,col) }
}

fn _conic(dict c,f64 ox,f64 oy,f64 s,int col,int segments) {
   sp.sector(c,ox+s*0.5,oy+s*0.5,s*0.5,-PI*0.5,0.0,col)
}

fn _stripes(dict c,f64 left,f64 y,f64 width,f64 rh,f64 px,f64 period,f64 bw,int col) {
   if period<=0.0 { return }
   mut f64 x=left+px-period*3.0
   ;; These upstream rows are clipped horizontally to their own width.
   ;; Bounded iteration is ample for all fixed ratios in the header.
   for i in range(64) {
      if x>=left+width+period { break }
      if x+bw>left && x<left+width {
         sp.rect(c,max(x,left),y,min(x+bw,left+width),y+rh,col)
      }
      x+=period
   }
}

fn _row_px(int row,f64 t,f64 width) f64 {
   def list kt=[0.0,0.125,0.25,0.375,0.45,0.55,0.625,0.75,0.875,1.0]
   def list values=[
      [-1.0,-1.0,0.0,0.0,0.0,0.0,0.0,1.0,1.0,1.0],
      [-1.0,-1.0,-1.0,0.0,0.0,0.0,0.0,0.0,1.0,1.0],
      [-1.0,-1.0,-1.0,-1.0,0.0,0.0,0.0,0.0,0.0,1.0],
      [-1.0,-1.0,-1.0,-1.0,0.0,0.0,0.0,0.0,1.0,1.0]]
   _kf(kt,values[row],10,t)*width
}

fn _rows4_rh(f64 height) f64 { height*0.25 }

fn _rows4(dict c,f64 left,f64 top,f64 width,f64 height,f64 period,f64 bw,f64 t,int col) {
   def f64 rh=height*0.25
   for row in range(4) { _stripes(c,left,top+float(row)*rh,width,rh,_row_px(row,t,width),period,bw,col) }
}

fn _row_py(int row,f64 t,f64 height) f64 {
   def list kt=[0.0,0.125,0.25,0.375,0.45,0.5,0.625,0.75,0.875,1.0]
   def list values=[
      [-1.0,-1.0,-1.0,-1.0,0.0,0.0,0.0,0.0,1.0,1.0],
      [-1.0,-1.0,-1.0,0.0,0.0,0.0,0.0,0.0,0.0,1.0],
      [-1.0,-1.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0],
      [-1.0,0.0,0.0,0.0,0.0,0.0,0.0,1.0,1.0,1.0]]
   _kf(kt,values[row],10,t)*height
}

fn _grid3(dict c,list centre,f64 cell,f64 dot_r,int col,int vis,list spread) {
   for gy in range(-1,2) {
      for gx in range(-1,2) {
         def int i=(gy+1)*3+gx+1
         if (vis&(1<<i))==0 { continue }
         def f64 sr=dot_r+float(spread.get(i,0.0))
         sp.dot(c,float(centre[0])+float(gx)*cell,float(centre[1])+float(gy)*cell,sr,col)
      }
   }
}

fn _rrect(dict c,f64 ccx,f64 ccy,f64 hwd,f64 hht,f64 ca,f64 sa,int col) {
   def list dx=[-hwd,hwd,hwd,-hwd]
   def list dy=[-hht,-hht,hht,hht]
   mut list pts=[]
   for k in range(4) {
      def f64 x=float(dx[k]),y=float(dy[k])
      pts=pts.append([ccx+x*ca-y*sa,ccy+x*sa+y*ca])
   }
   sp.poly(c,pts,col)
}

;; SpinnerFadeBars
fn _fade_bars(dict c,dict o) {
   def int bars=sp.count(o,"bars",3,1,64)
   def f64 w=max(0.001,sp.num(o,"w",2.0*_r(c)/float(bars)))
   def f64 radius=w*0.5*float(bars)
   def f64 start=_phase(c,o,2.8)
   def int col=int(c["color"])
   def bool scale=sp.flag(o,"scale",false)
   def f64 offset=PI/float(bars)
   for i in range(bars) {
      def f64 a=start+PI-float(i)*offset
      def int ink=sp.fade(col,max(0.1,sin(a*0.8)))
      def f64 h=(scale ? 0.6+0.4*_alpha(ink) : 1.0)*radius
      def f64 x=-radius+float(i)*w*1.5
      sp.rect(c,x-w*0.5,-h*0.8,x+w*0.5,h*0.8,ink)
   }
}

;; SpinnerBarsRotateFade
fn _rotate_fade(dict c,dict o) {
   def f64 rmax=max(0.001,sp.num(o,"rmax",_r(c)))
   def f64 rmin=clamp(sp.num(o,"rmin",rmax*0.5),0.0,rmax)
   def int requested=sp.count(o,"bars",6,1,128)
   def int bars=int(min(requested,32))
   def f64 offset=PI/float(requested)
   def f64 phase=_phase(c,o,2.8)
   def f64 start=phase-sp.mod(phase,offset)
   def f64 t=_th(o)
   def int col=int(c["color"])
   for i in range(bars+1) {
      def f64 a=start+float(i)*offset
      def f64 ca=cos(a),sa=sin(a)
      sp.line(c,ca*rmin,sa*rmin,ca*rmax,sa*rmax,t,sp.fade(col,max(0.1,float(i)/float(bars))))
   }
}

;; SpinnerBarsScaleMiddle
fn _scale_middle(dict c,dict o) {
   def int bars=sp.count(o,"bars",3,1,64)
   def f64 w=max(0.001,sp.num(o,"w",_r(c)/float(bars)))
   def f64 radius=w*float(bars)
   def f64 start=_phase(c,o,2.8)
   def int col=int(c["color"])
   def f64 offset=PI/float(bars)
   for i in range(bars) {
      def f64 a=start+PI-float(i)*offset
      def f64 h=(0.4+0.6*max(0.1,sin(a*0.8)))*radius*0.8
      def f64 x=float(i)*w*1.5
      sp.rect(c,x-w*0.5,-h,x+w*0.5,h,col)
      if i!=0 { sp.rect(c,-x-w*0.5,-h,-x+w*0.5,h,col) }
   }
}

;; SpinnerBarChartSine
fn _chart_sine(dict c,dict o) {
   def f64 r=_r(c)
   def f64 thickness=_th(o)
   def f64 start=_phase(c,o,2.8)
   def int bars=sp.count(o,"bars",5,1,64)
   def int mode=_mode(o)
   def int col=int(c["color"])
   def f64 offset=PI/float(bars)
   def int n=_n(r)
   for i in range(bars) {
      def f64 ab=sp.ease(mode,[start+float(i)*PI/2.0/float(n),PI,1.0,0.0])
      def f64 a=start+ab+PI-float(i)*offset
      def int ink=sp.fade(col,max(0.1,sin(a*0.8)))
      def f64 h=mode!=0 ? sin(a)*r : (0.6+0.4*_alpha(ink))*r*2.0
      def f64 halfs=mode!=0 ? 0.0 : r
      def f64 x=-r+float(i)*thickness*1.5
      sp.rect(c,x-thickness*0.5,halfs,x+thickness*0.5,halfs-h*0.8,ink)
   }
}

;; SpinnerBarChartAdvSine (upstream mode parameter is unused).
fn _chart_adv_sine(dict c,dict o) {
   def f64 r=_r(c)
   def f64 t=_th(o)
   def f64 start=_phase(c,o,2.8)
   def int bars=int(clamp(2.0*r/t,0.0,128.0))
   if bars==0 { return }
   def f64 offset=PI/2.0/float(bars)
   def int col=int(c["color"])
   for i in range(bars) {
      def f64 a=start+PI/2.0-float(i)*offset
      def f64 halfsx=t*sin(a)
      def f64 halfsy=max(0.1,sin(a)+1.0)*r*0.5
      def f64 x=-r+float(i)*t*1.5+halfsx
      sp.rect(c,x-t*0.5,halfsy,x+t*0.5,-halfsy,col)
   }
}

;; SpinnerBarChartAdvSineFade (upstream mode parameter is unused).
fn _chart_adv_sine_fade(dict c,dict o) {
   def f64 r=_r(c)
   def f64 t=_th(o)
   def f64 start=_phase(c,o,2.8)
   def int bars=int(clamp(2.0*r/t,0.0,128.0))
   if bars==0 { return }
   def f64 offset=PI/2.0/float(bars)
   def int col=int(c["color"])
   for i in range(bars) {
      def f64 a=start-float(i)*offset
      def f64 halfsy=max(0.1,cos(a)+1.0)*r*0.5
      def f64 x=-r+float(i)*t
      sp.rect(c,x-t*0.5,halfsy,x+t*0.5,-halfsy,sp.fade(col,max(0.1,halfsy/r)))
   }
}

;; SpinnerBarChartRainbow
fn _chart_rainbow(dict c,dict o) {
   def f64 r=_r(c)
   def f64 t=_th(o)
   def f64 start=_phase(c,o,2.8)
   def f64 hspeed=0.1+sin(float(c["time"])*0.1)*0.05
   def int bars=sp.count(o,"bars",5,1,64)
   def int mode=_mode(o)
   def list coeff=[4.0,13.0,3.4,8.7,25.0,11.0]
   def list hsv=sp.rgb_hsv(int(c["color"]))
   for i in range(bars) {
      def int ink=_hue(hsv,float(i)*0.1)
      def f64 h=(0.6+0.4*sin(start+1.0+float(coeff[i%6])*float(i)*hspeed))*2.0*r+sp.ease(mode,[start,r])
      def f64 x=-r+float(i)*t*1.5
      sp.rect(c,x-t*0.5,r,x+t*0.5,r-h*0.8,ink)
   }
}

;; SpinnerFluid
fn _fluid(dict c,dict o) {
   def f64 r=_r(c)
   def f64 phase=_phase(c,o,2.8)
   def int bars=sp.count(o,"bars",3,1,32)
   def int n=_n(r)
   def f64 jk=r*2.0/float(n)
   def list coeff=[[0.15,0.1,0.1],[0.033,0.15,0.8],[0.017,0.25,0.6],[0.037,0.1,0.4],[0.25,0.1,0.3],[0.11,0.1,0.2]]
   def list hsv=sp.rgb_hsv(int(c["color"]))
   for i in range(bars) {
      def list row=coeff[i%6]
      def f64 a=float(row[0]),alpha=float(row[1]),v=float(row[2])
      def int ink=sp.fade(_hue(hsv,-float(i)*0.1),alpha)
      for j in range(n) {
         def f64 h=(0.6+0.3*sin(phase*v*2.0+2.0*a*float(j)*jk))*(r*2.0*v)
         sp.rect(c,-r+float(j)*jk,r,-r+float(j+1)*jk,r-h,ink)
      }
   }
}

;; SpinnerFluidPoints
fn _fluid_points(dict c,dict o) {
   def f64 r=_r(c)
   def f64 t=_th(o)
   def f64 phase=_phase(c,o,2.8)
   def f64 delta=sp.num(o,"delta",0.35)
   def int dots=sp.count(o,"dots",6,1,64)
   def int n=_n(r)
   def f64 jk=r*2.0/float(n)
   def list hsv=sp.rgb_hsv(int(c["color"]))
   for j in range(n) {
      def f64 h=(0.6+delta*sin(phase*0.8*2.0+2.0*0.033*float(j)*jk))*(r*2.0*0.8)
      for i in range(dots) {
         sp.dot(c,-r+float(j)*jk,r-h/float(dots)*float(i),t,_hue(hsv,-float(i)*0.1))
      }
   }
}

;; Position helper for the translated ImVec2 constructor.
fn _pt(f64 x,f64 y) list { [x,y] }

;; SpinnerBarsSeqPulse
fn _bars_seq_pulse(dict ctx,dict o) {
   def f64 radius=_r(ctx)
   def f64 thickness=_th(o)
   def f64 phase=_phase(ctx,o)
   def int mode=_mode(o)
   def int color=int(ctx["color"])
   def f64 W=radius * 2.0
   def f64 H=W
   def f64 halfH=H * 0.5
   def f64 hw=thickness * 0.5
   def list cx=[0.0 - 0.4 * W, 0.0, 0.0 + 0.4 * W]
   def f64 t=_anim(sp.mod(phase, 1.0), mode)
   def int c=sp.fade(color, 1.0)
   if mode == 1 {
      def f64 hh=(0.55 + 0.45 * sin(t * PI * 2.0)) * halfH
      for i in range(3) {
         _v(ctx, float(cx[i]), 0.0 - hh, 0.0 + hh, hw, c)
      }
   } else {
      def list kt=[0.0, 0.33, 0.5, 0.66, 1.0]
      def list h0=[1.0, 0.1, 1.0, 1.0, 1.0]
      def list h1=[1.0, 1.0, 0.1, 1.0, 1.0]
      def list h2=[1.0, 1.0, 1.0, 0.1, 1.0]
      def list hs=[_kf(kt, h0, 5, t), _kf(kt, h1, 5, t), _kf(kt, h2, 5, t)]
      for i in range(3) {
         def f64 hh=float(hs[i]) * halfH
         _v(ctx, float(cx[i]), 0.0 - hh, 0.0 + hh, hw, c)
      }
   }
}

;; SpinnerBarsCascadeGrow
fn _bars_cascade_grow(dict ctx,dict o) {
   def f64 radius=_r(ctx)
   def f64 thickness=_th(o)
   def f64 phase=_phase(ctx,o)
   def int mode=_mode(o)
   def int color=int(ctx["color"])
   def f64 W=radius * 2.0
   def f64 H=W
   def f64 halfH=H * 0.5
   def f64 hw=thickness * 0.5
   def list cx=[0.0 - 0.4 * W, 0.0, 0.0 + 0.4 * W]
   def f64 t=_anim(sp.mod(phase, 1.0), mode)
   def list kt=[0.0, 0.2, 0.4, 0.6, 0.8, 1.0]
   def list h0=[1.0, 0.6, 0.8, 1.0, 1.0, 1.0]
   def list h1=[1.0, 1.0, 0.6, 0.8, 1.0, 1.0]
   def list h2=[1.0, 1.0, 1.0, 0.6, 0.8, 1.0]
   def list hs=[_kf(kt, h0, 6, t), _kf(kt, h1, 6, t), _kf(kt, h2, 6, t)]
   def f64 yt=0.0 - halfH
   def f64 yb=0.0 + halfH
   def int c=sp.fade(color, 1.0)
   for i in range(3) {
      def f64 hh=float(hs[i]) * H
      if mode == 1 {
         _v(ctx, float(cx[i]), yt, yt + hh, hw, c)
      } else {
         _v(ctx, float(cx[i]), yb - hh, yb, hw, c)
      }
   }
}

;; SpinnerBarsRise
fn _bars_rise(dict ctx,dict o) {
   def f64 radius=_r(ctx)
   def f64 thickness=_th(o)
   def f64 phase=_phase(ctx,o)
   def int mode=_mode(o)
   def int color=int(ctx["color"])
   def f64 W=radius * 2.0
   def f64 H=W
   def f64 halfH=H * 0.5
   def f64 hw=thickness * 0.5
   def list cx=[0.0 - 0.4 * W, 0.0, 0.0 + 0.4 * W]
   def f64 barH=H / 3.0
   def f64 t=_anim(sp.mod(phase, 1.0), mode)
   def int c=sp.fade(color, 1.0)
   for i in range(3) {
      def f64 ph=sp.mod(t + float(((mode == 1) ? (3 - i) : (i + 1))) / 6.0, 1.0)
      def f64 yC=0.0 + halfH - barH * 0.5 - ph * (H - barH)
      _v(ctx, float(cx[i]), yC - barH * 0.5, yC + barH * 0.5, hw, c)
   }
}

;; SpinnerBarsCornerHop
fn _bars_corner_hop(dict ctx,dict o) {
   def f64 radius=_r(ctx)
   def f64 thickness=_th(o)
   def f64 phase=_phase(ctx,o)
   def int mode=_mode(o)
   def int color=int(ctx["color"])
   def f64 W=radius * 2.0
   def f64 H=W
   def f64 halfH=H * 0.5
   def f64 hw=thickness * 0.5
   def list cx=[0.0 - 0.4 * W, 0.0, 0.0 + 0.4 * W]
   def f64 t=_anim(sp.mod(phase, 1.0), mode)
   def list kt=[0.0, 0.33, 0.5, 0.66, 1.0]
   def list a0=[1.0, 0.5, 0.0, 0.0, 0.0]
   def list a1=[1.0, 1.0, 0.5, 0.0, 0.0]
   def list a2=[1.0, 1.0, 1.0, 0.5, 0.0]
   def f64 yt=0.0 - halfH
   def f64 yb=0.0 + halfH
   def int c=sp.fade(color, 1.0)
   for i in range(3) {
      def list av=_choose(i==0,a0,_choose(i==1,a1,a2))
      def f64 ay=_kf(kt, av, 5, t)
      if mode == 1 {
         _v(ctx, float(cx[i]), yt, yt + (1.0 - ay) * H, hw, c)
      } else {
         _v(ctx, float(cx[i]), yt + ay * H, yb, hw, c)
      }
   }
}

;; SpinnerBarsDiagonalGrow
fn _bars_diagonal_grow(dict ctx,dict o) {
   def f64 radius=_r(ctx)
   def f64 thickness=_th(o)
   def f64 phase=_phase(ctx,o)
   def int mode=_mode(o)
   def int color=int(ctx["color"])
   def f64 W=radius * 2.0
   def f64 H=W / 0.75
   def f64 halfH=H * 0.5
   def f64 hw=thickness * 0.5
   def list cx=[0.0 - 0.4 * W, 0.0, 0.0 + 0.4 * W]
   def f64 t=_anim(sp.mod(phase, 1.0), mode)
   def list kt=[0.0, 0.2, 0.4, 0.6, 0.8, 1.0]
   def list axm=[0.0, 0.0, 0.5, 1.0, 0.5, 0.0]
   def list ay0=[1.0, 0.5, 0.0, 1.0, 1.0, 1.0]
   def list ay1=[1.0, 1.0, 0.5, 0.0, 1.0, 1.0]
   def list ay2=[1.0, 1.0, 1.0, 0.5, 0.0, 1.0]
   def f64 yt=0.0 - halfH
   def f64 yb=0.0 + halfH
   def f64 bh=0.65 * H
   def int c=sp.fade(color, 1.0)
   for i in range(3) {
      def list ayv=_choose(i==0,ay0,_choose(i==1,ay1,ay2))
      def f64 ay=_kf(kt, ayv, 6, t)
      def f64 axp=(mode == 1) ? _kf(kt, axm, 6, t) : 0.0
      def f64 x=float(cx[i]) + (axp - 0.5) * 0.8 * W
      _v(ctx, x, yt + ay * (H - bh), yt + ay * (H - bh) + bh, hw, c)
   }
}

;; SpinnerBarsBounceCenter
fn _bars_bounce_center(dict ctx,dict o) {
   def f64 radius=_r(ctx)
   def f64 thickness=_th(o)
   def f64 phase=_phase(ctx,o)
   def int mode=_mode(o)
   def int color=int(ctx["color"])
   def f64 W=radius * 2.0
   def f64 H=W / 0.75
   def f64 halfH=H * 0.5
   def f64 hw=thickness * 0.5
   def list cx=[0.0 - 0.4 * W, 0.0, 0.0 + 0.4 * W]
   def f64 t=_anim(sp.mod(phase, 1.0), mode)
   def list kt=[0.0, 0.2, 0.4, 0.6, 0.8, 1.0]
   def list ay0=[0.5, 0.0, 1.0, 0.5, 0.5, 0.5]
   def list ay1=[0.5, 0.5, 0.0, 1.0, 0.5, 0.5]
   def list ay2=[0.5, 0.5, 0.5, 0.0, 1.0, 0.5]
   def f64 bh=0.5 * H
   def int c=sp.fade(color, 1.0)
   for i in range(3) {
      def list ayv=_choose(i==0,ay0,_choose(i==1,ay1,ay2))
      def f64 ay=_kf(kt, ayv, 6, t)
      def f64 yC=0.0 - halfH + ay * H
      def f64 hwv=(mode == 1) ? hw * (0.35 + 0.65 * ay) : hw
      _v(ctx, float(cx[i]), yC - bh * 0.5, yC + bh * 0.5, hwv, c)
   }
}

;; SpinnerBarsScaleAlt
fn _bars_scale_alt(dict ctx,dict o) {
   def f64 radius=_r(ctx)
   def f64 thickness=_th(o)
   def f64 phase=_phase(ctx,o)
   def int mode=_mode(o)
   def int color=int(ctx["color"])
   def f64 W=radius * 2.0
   def f64 H=W / 0.75
   def f64 halfH=H * 0.5
   def f64 hw=thickness * 0.5
   def list cx=[0.0 - 0.4 * W, 0.0, 0.0 + 0.4 * W]
   def f64 ph=sp.mod(phase, 2.0)
   def f64 t=_anim((ph <= 1.0) ? ph : 2.0 - ph, mode)
   def list kt=[0.0, 0.2, 0.4, 0.6, 0.8, 1.0]
   def list h0=[0.5, 0.2, 0.5, 1.0, 0.5, 0.5]
   def list h1=[0.5, 0.5, 0.2, 0.5, 1.0, 0.5]
   def list h2=[0.5, 0.5, 0.5, 0.2, 0.5, 1.0]
   def int c=sp.fade(color, 1.0)
   if mode == 1 {
      def f64 h=_kf(kt, h0, 6, t) * halfH
      for i in range(3) {
         _v(ctx, float(cx[i]), 0.0 - h, 0.0 + h, hw, c)
      }
   } else {
      def list hs=[_kf(kt, h0, 6, t), _kf(kt, h1, 6, t), _kf(kt, h2, 6, t)]
      for i in range(3) {
         def f64 h=float(hs[i]) * halfH
         _v(ctx, float(cx[i]), 0.0 - h, 0.0 + h, hw, c)
      }
   }
}

;; SpinnerBarsCornerWave
fn _bars_corner_wave(dict ctx,dict o) {
   def f64 radius=_r(ctx)
   def f64 thickness=_th(o)
   def f64 phase=_phase(ctx,o)
   def int mode=_mode(o)
   def int color=int(ctx["color"])
   def f64 W=radius * 2.0
   def f64 H=W / 0.75
   def f64 halfH=H * 0.5
   def f64 hw=thickness * 0.5
   def list cx=[0.0 - 0.4 * W, 0.0, 0.0 + 0.4 * W]
   def f64 t=_anim(sp.mod(phase, 1.0), mode)
   def list kt=[0.0, 0.1667, 0.3333, 0.5, 0.6667, 0.8333, 1.0]
   def list ay0=[1.0, 0.0, 0.0, 0.0, 1.0, 1.0, 1.0]
   def list ay1=[1.0, 1.0, 0.0, 0.0, 0.0, 1.0, 1.0]
   def list ay2=[1.0, 1.0, 1.0, 0.0, 0.0, 0.0, 1.0]
   def f64 yt=0.0 - halfH
   def f64 bh=0.65 * H
   def int c=sp.fade(color, 1.0)
   for i in range(3) {
      def list ayv=_choose(mode==1,ay2,_choose(i==0,ay0,_choose(i==1,ay1,ay2)))
      def f64 ay=_kf(kt, ayv, 7, t)
      _v(ctx, float(cx[i]), yt + ay * (H - bh), yt + ay * (H - bh) + bh, hw, c)
   }
}

;; SpinnerBarsJump
fn _bars_jump(dict ctx,dict o) {
   def f64 radius=_r(ctx)
   def f64 thickness=_th(o)
   def f64 phase=_phase(ctx,o)
   def int mode=_mode(o)
   def int color=int(ctx["color"])
   def f64 W=radius * 2.0
   def f64 H=W / 0.75
   def f64 halfH=H * 0.5
   def f64 hw=thickness * 0.5
   def list cx=[0.0 - 0.4 * W, 0.0, 0.0 + 0.4 * W]
   def f64 t=_anim(sp.mod(phase, 1.0), mode)
   def list kt=[0.0, 0.33, 0.66, 1.0]
   def list ay0=[0.0, 1.0, 0.0, 0.0]
   def list ay1=[1.0, 0.0, 1.0, 1.0]
   def list ay2=[0.0, 1.0, 0.0, 0.0]
   def list ayM=[0.5, 0.0, 0.5, 1.0]
   def f64 bh=0.6 * H
   def int c=sp.fade(color, 1.0)
   for i in range(3) {
      def list ayv=_choose(mode==1,ayM,_choose(i==0,ay0,_choose(i==1,ay1,ay2)))
      def f64 ay=_kf(kt, ayv, 4, t)
      def f64 yC=0.0 - halfH + ay * (H - bh) + bh * 0.5
      _v(ctx, float(cx[i]), yC - bh * 0.5, yC + bh * 0.5, hw, c)
   }
}

;; SpinnerBarsDoubleRow
fn _bars_double_row(dict ctx,dict o) {
   def f64 radius=_r(ctx)
   def f64 phase=_phase(ctx,o)
   def int mode=_mode(o)
   def int color=int(ctx["color"])
   def f64 W=radius * 2.0
   def f64 H=W / 1.2
   def f64 halfH=H * 0.5
   def f64 segW=W / 6.0
   def f64 bh=halfH
   def f64 t=_anim(sp.mod(phase, 1.0), mode)
   def list kt=[0.0, 0.33, 0.66, 1.0]
   def list px0=[0.5, 0.0, 1.0, 0.5]
   def list px1=[0.5, 1.0, 0.0, 0.5]
   def int c=sp.fade(color, 1.0)
   def f64 left=0.0 - W * 0.5
   for row in range(2) {
      def f64 y0=0.0 - halfH + float(row) * bh
      def f64 y1=y0 + bh
      def f64 tr=(mode == 1) ? (row == 0 ? t : 1.0 - t) : t
      def list pxv=_choose(row==0,px0,px1)
      def f64 px=_kf(kt, pxv, 4, tr)
      def f64 x0=left + px * (W - segW)
      _rect(ctx, _pt(x0, y0), _pt(x0 + segW, y1), c)
      _rect(ctx, _pt(x0 + segW * 2.0, y0), _pt(x0 + segW * 3.0, y1), c)
      _rect(ctx, _pt(x0 + segW * 4.0, y0), _pt(x0 + segW * 5.0, y1), c)
   }
}

;; SpinnerBarsSixPulse
fn _bars_six_pulse(dict ctx,dict o) {
   def f64 radius=_r(ctx)
   def f64 phase=_phase(ctx,o)
   def int mode=_mode(o)
   def int color=int(ctx["color"])
   def f64 W=radius * 2.0
   def f64 H=W
   def f64 t=_anim(sp.mod(phase, 1.0), mode)
   def list kt=[0.0, 0.8, 0.9, 1.0]
   def list hf=[0.5, 0.3, 0.5, 0.5]
   def int c=sp.fade(color, 1.0)
   def f64 left=0.0 - radius
   def f64 top=0.0 - radius
   def list ax=[0.0, 0.0, 0.5, 0.5, 1.0, 1.0]
   def list ay=[0.0, 1.0, 0.0, 1.0, 0.0, 1.0]
   if mode == 1 {
      for i in range(6) {
         def f64 ti=sp.mod(t + float(i) / 6.0, 1.0)
         def f64 h=_kf(kt, hf, 4, ti)
         _box(ctx, left, top, W, H, float(ax[i]), float(ay[i]), 0.2, h, c)
      }
   } else {
      def f64 h=_kf(kt, hf, 4, t)
      _six(left, W, top, H, h, c, ctx)
   }
}

;; SpinnerBarsSixStagger
fn _bars_six_stagger(dict ctx,dict o) {
   def f64 radius=_r(ctx)
   def f64 phase=_phase(ctx,o)
   def int mode=_mode(o)
   def int color=int(ctx["color"])
   def f64 W=radius * 2.0
   def f64 H=W
   def f64 t=_anim(sp.mod(phase, 1.0), mode)
   def list kt=[0.0, 0.1667, 0.3333, 0.5, 0.6667, 0.8333, 1.0]
   def list h0=[0.5, 0.3, 0.3, 0.3, 0.5, 0.5, 0.5]
   def list h1=[0.5, 0.3, 0.3, 0.3, 0.5, 0.5, 0.5]
   def list h2=[0.5, 0.5, 0.3, 0.3, 0.3, 0.5, 0.5]
   def list h3=[0.5, 0.5, 0.3, 0.3, 0.5, 0.5, 0.5]
   def list h4=[0.5, 0.5, 0.5, 0.3, 0.3, 0.3, 0.5]
   def list h5=[0.5, 0.5, 0.5, 0.3, 0.3, 0.3, 0.5]
   def list hs=[h0, h1, h2, h3, h4, h5]
   def list ax=[0.0, 0.0, 0.5, 0.5, 1.0, 1.0]
   def list ay=[0.0, 1.0, 0.0, 1.0, 0.0, 1.0]
   def int c=sp.fade(color, 1.0)
   def f64 left=0.0 - radius
   def f64 top=0.0 - radius
   for i in range(6) {
      def int si=(mode == 1) ? (5 - i) : i
      _box(ctx, left, top, W, H, float(ax[i]), float(ay[i]), 0.2, _kf(kt, hs[si], 7, t), c)
   }
}

;; SpinnerBarsMorphPlus
fn _bars_morph_plus(dict ctx,dict o) {
   def f64 radius=_r(ctx)
   def f64 phase=_phase(ctx,o)
   def int mode=_mode(o)
   def int color=int(ctx["color"])
   def f64 W=radius * 2.0
   def f64 H=W
   def f64 ph=sp.mod(phase, 2.0)
   def f64 t=_anim((ph <= 1.0) ? ph : 2.0 - ph, mode)
   def list kt=[0.0, 0.1, 0.5, 0.9, 1.0]
   def list wf=[0.2, 0.2, 0.2, 1.0, 1.0]
   def list hf=[1.0, 1.0, 0.2, 0.2, 0.2]
   def list ax=[0.0, 0.0, 0.5, 1.0, 1.0]
   def list ay=[0.0, 1.0, 0.5, 0.0, 1.0]
   def int c=sp.fade(color, 1.0)
   def f64 left=0.0 - radius
   def f64 top=0.0 - radius
   for i in range(5) {
      def f64 ti=(mode == 1) ? sp.mod(t + float(i) * 0.15, 1.0) : t
      def f64 w=_kf(kt, wf, 5, ti)
      def f64 h=_kf(kt, hf, 5, ti)
      _box(ctx, left, top, W, H, float(ax[i]), float(ay[i]), w, h, c)
   }
}

;; SpinnerBarsFlipSix
fn _bars_flip_six(dict ctx,dict o) {
   def f64 radius=_r(ctx)
   def f64 phase=_phase(ctx,o)
   def int mode=_mode(o)
   def int color=int(ctx["color"])
   def f64 W=radius * 2.0
   def f64 H=W
   def f64 time=phase
   def f64 ph=sp.mod(time * 2.0, 2.0)
   def f64 ts=_anim((ph <= 1.0) ? ph : 2.0 - ph, mode)
   def list ks=[0.0, 0.1, 1.0]
   def list hs=[1.0, 1.0, 0.2]
   def f64 hf=_kf(ks, hs, 3, ts)
   def bool flip=(mode == 1) ? (sp.mod(time, 1.0) >= 0.5) : (sp.mod(time * 0.5, 1.0) >= 0.5)
   def list ax0=[0.0, 0.0, 0.5, 0.5, 1.0, 1.0]
   def list ay0=[0.0, 1.0, 0.5, 0.5, 0.0, 1.0]
   def list ax1=[0.0, 0.0, 0.5, 0.5, 1.0, 1.0]
   def list ay1=[0.5, 0.5, 0.0, 1.0, 0.5, 0.5]
   def int c=sp.fade(color, 1.0)
   def f64 left=0.0 - radius
   def f64 top=0.0 - radius
   for i in range(6) {
      _box(ctx, left, top, W, H, flip ? float(ax1[i]) : float(ax0[i]), flip ? float(ay1[i]) : float(ay0[i]), 0.2, hf, c)
   }
}

;; SpinnerBarsSwapTriBottom
fn _bars_swap_tri_bottom(dict ctx,dict o) {
   def f64 radius=_r(ctx)
   def f64 phase=_phase(ctx,o)
   def int mode=_mode(o)
   def int color=int(ctx["color"])
   def f64 W=radius * 2.0
   def f64 H=W
   def f64 t=_anim(sp.mod(phase, 1.0), mode)
   def list ks=[0.0, 0.33, 0.66, 1.0]
   def list hs=[1.0, 0.4, 0.4, 1.0]
   def f64 hf=_kf(ks, hs, 4, t)
   def list ax0=[0.0, 0.5, 1.0]
   def list ay0=[0.0, 1.0, 1.0]
   def list ax1=[1.0, 0.0, 0.5]
   def list ay1=[0.0, 1.0, 1.0]
   def list axt=[0.0, 0.5, 1.0]
   def list ayt=[1.0, 1.0, 1.0]
   def bool phase2=t >= 0.66
   def int c=sp.fade(color, 1.0)
   def f64 left=0.0 - radius
   def f64 top=0.0 - radius
   for i in range(3) {
      if mode == 1 {
         _box(ctx, left, top, W, H, float(axt[i]), float(ayt[i]), 0.2, hf, c)
      } else {
         _box(ctx, left, top, W, H, phase2 ? float(ax1[i]) : float(ax0[i]), phase2 ? float(ay1[i]) : float(ay0[i]), 0.2, hf, c)
      }
   }
}

;; SpinnerBarsSwapTriZigzag
fn _bars_swap_tri_zigzag(dict ctx,dict o) {
   def f64 radius=_r(ctx)
   def f64 phase=_phase(ctx,o)
   def int mode=_mode(o)
   def int color=int(ctx["color"])
   def f64 W=radius * 2.0
   def f64 H=W
   def f64 t=_anim(sp.mod(phase, 1.0), mode)
   def list ks=[0.0, 0.33, 0.66, 1.0]
   def list hs=[1.0, 0.4, 0.4, 1.0]
   def f64 hf=_kf(ks, hs, 4, t)
   def list ax0=[0.0, 0.5, 1.0]
   def list ay0=[0.0, 1.0, 0.0]
   def list ax1=[0.0, 0.5, 1.0]
   def list ay1=[1.0, 0.0, 1.0]
   def list axt=[0.0, 0.5, 1.0]
   def list ayt=[0.0, 0.0, 0.0]
   def bool phase2=t >= 0.66
   def int c=sp.fade(color, 1.0)
   def f64 left=0.0 - radius
   def f64 top=0.0 - radius
   for i in range(3) {
      if mode == 1 {
         _box(ctx, left, top, W, H, float(axt[i]), float(ayt[i]), 0.2, hf, c)
      } else {
         _box(ctx, left, top, W, H, phase2 ? float(ax1[i]) : float(ax0[i]), phase2 ? float(ay1[i]) : float(ay0[i]), 0.2, hf, c)
      }
   }
}

;; SpinnerBarsMorphDiagonal
fn _bars_morph_diagonal(dict ctx,dict o) {
   def f64 radius=_r(ctx)
   def f64 phase=_phase(ctx,o)
   def int mode=_mode(o)
   def int color=int(ctx["color"])
   def f64 W=radius * 2.0
   def f64 H=W
   def f64 ph=sp.mod(phase, 2.0)
   def f64 t=_anim((ph <= 1.0) ? ph : 2.0 - ph, mode)
   def list kt=[0.0, 0.1, 0.5, 0.9, 1.0]
   def list wf=[0.2, 0.2, 0.2, 1.0, 1.0]
   def list hf=[1.0, 1.0, 0.2, 0.2, 0.2]
   def list ax=[0.0, 0.5, 1.0]
   def list ay=[0.0, 0.5, 1.0]
   def int c=sp.fade(color, 1.0)
   def f64 left=0.0 - radius
   def f64 top=0.0 - radius
   for i in range(3) {
      def f64 ti=(mode == 1) ? sp.mod(t + float(i) / 3.0, 1.0) : t
      def f64 w=_kf(kt, wf, 5, ti)
      def f64 h=_kf(kt, hf, 5, ti)
      _box(ctx, left, top, W, H, float(ax[i]), float(ay[i]), w, h, c)
   }
}

;; SpinnerBarsSlideDiagonal
fn _bars_slide_diagonal(dict ctx,dict o) {
   def f64 radius=_r(ctx)
   def f64 phase=_phase(ctx,o)
   def int mode=_mode(o)
   def int color=int(ctx["color"])
   def f64 W=radius * 2.0
   def f64 H=W
   def f64 t=_anim(sp.mod(phase, 1.0), mode)
   def list ks=[0.0, 0.33, 0.66, 1.0]
   def list hs=[1.0, 0.2, 0.2, 1.0]
   def f64 hf=_kf(ks, hs, 4, t)
   def list ax0=[0.0, 0.5, 1.0]
   def list ay0=[0.0, 0.5, 1.0]
   def list ax1=[1.0, 0.5, 0.0]
   def list ay1=[1.0, 0.5, 0.0]
   def bool phase2=t >= 0.66
   def int c=sp.fade(color, 1.0)
   def f64 left=0.0 - radius
   def f64 top=0.0 - radius
   for i in range(3) {
      _box(ctx, left, top, W, H, phase2 ? float(ax1[i]) : float(ax0[i]), phase2 ? float(ay1[i]) : float(ay0[i]), 0.2, hf, c)
   }
}

;; SpinnerBarsConicAlternate
fn _bars_conic_alternate(dict ctx,dict o) {
   def f64 radius=_r(ctx)
   def f64 phase=_phase(ctx,o)
   def int mode=_mode(o)
   def int color=int(ctx["color"])
   def int num_segments=_n(radius)
   def f64 W=radius * 2.0
   def f64 H=W
   def f64 s=0.4 * W
   def f64 ph=sp.mod(phase, 2.0)
   def f64 t=_anim((ph <= 1.0) ? ph : 2.0 - ph, mode)
   def list kt=[0.0, 0.1, 0.5, 0.9, 1.0]
   def list px=[0.0, 0.0, W / 3.0, W / 3.0, 0.0]
   def list py=[H / 3.0, H / 3.0, H / 3.0, 0.0, 0.0]
   def int c=sp.fade(color, 1.0)
   def f64 left=0.0 - radius
   def f64 top=0.0 - radius
   def f64 tx=_kf(kt, px, 5, t)
   def f64 ty=_kf(kt, py, 5, t)
   if mode == 1 {
      _conic(ctx, left + tx, top + ty, s, c, num_segments)
      _conic(ctx, left + W - s - tx, top + H - s - ty, s, c, num_segments)
   } else {
      _conic(ctx, left, top, s, c, num_segments)
      _conic(ctx, left + tx, top + ty, s, c, num_segments)
   }
}

;; SpinnerBarsConicWalk
fn _bars_conic_walk(dict ctx,dict o) {
   def f64 radius=_r(ctx)
   def f64 phase=_phase(ctx,o)
   def int mode=_mode(o)
   def int color=int(ctx["color"])
   def int num_segments=_n(radius)
   def f64 W=radius * 2.0
   def f64 H=W
   def f64 s=0.4 * W
   def f64 third=H / 3.0
   def f64 t=_anim(sp.mod(phase, 1.0), mode)
   def list kt=[0.0, 0.2, 0.33, 0.66, 0.8, 1.0]
   def list x0=[0.0, 0.0, 0.0, 0.0, 0.0, 0.0]
   def list y0=[0.0, 0.0, third, third, third, third]
   def list x1=[0.0, 0.0, W / 3.0, W / 3.0, 0.0, 0.0]
   def list y1=[third, third, third, 0.0, 0.0, 0.0]
   def int c=sp.fade(color, 1.0)
   def f64 left=0.0 - radius
   def f64 top=0.0 - radius
   if mode == 1 {
      def f64 tx=_kf(kt, x1, 6, t)
      def f64 ty=_kf(kt, y1, 6, t)
      _conic(ctx, left + tx, top + ty, s, c, num_segments)
   } else {
      _conic(ctx, left + _kf(kt, x0, 6, t), top + _kf(kt, y0, 6, t), s, c, num_segments)
      _conic(ctx, left + _kf(kt, x1, 6, t), top + _kf(kt, y1, 6, t), s, c, num_segments)
   }
}

;; SpinnerBarsMarchIn
fn _bars_march_in(dict ctx,dict o) {
   def f64 radius=_r(ctx)
   def f64 phase=_phase(ctx,o)
   def int mode=_mode(o)
   def int color=int(ctx["color"])
   def f64 W=radius * 2.0
   def f64 H=W
   def f64 period=W * 0.4
   def f64 bw=W * 0.2
   def f64 t=_anim(sp.mod(phase / 1.5, 1.0), mode)
   def int c=sp.fade(color, 1.0)
   def f64 left=0.0 - radius
   def f64 top=0.0 - radius
   def f64 rh=_rows4_rh(H)
   if mode == 1 {
      def f64 px=_row_px(0, t, W)
      for r in range(4) {
         _stripes(ctx, left, top + float(r) * rh, W, rh, px, period, bw, c)
      }
   } else {
      _rows4(ctx, left, top, W, H, period, bw, t, c)
   }
}

;; SpinnerBarsMarchDown
fn _bars_march_down(dict ctx,dict o) {
   def f64 radius=_r(ctx)
   def f64 phase=_phase(ctx,o)
   def int mode=_mode(o)
   def int color=int(ctx["color"])
   def f64 W=radius * 2.0
   def f64 H=W
   def f64 rh=_rows4_rh(H)
   def f64 period=W * 0.4
   def f64 bw=W * 0.2
   def f64 t=_anim(sp.mod(phase / 1.5, 1.0), mode)
   def int c=sp.fade(color, 1.0)
   def f64 left=0.0 - radius
   def f64 top=0.0 - radius
   for r in range(4) {
      def f64 py=(mode == 1) ? - _row_py(r, t, H) : _row_py(r, t, H)
      def f64 y=top + float(r) * rh + py
      _stripes(ctx, left, y, W, rh, 0.0, period, bw, c)
   }
}

;; SpinnerBarsWaveSkew
fn _bars_wave_skew(dict ctx,dict o) {
   def f64 radius=_r(ctx)
   def f64 phase=_phase(ctx,o)
   def int mode=_mode(o)
   def int color=int(ctx["color"])
   def f64 H=radius * 2.0
   def f64 W=H * 1.6
   def f64 rh=_rows4_rh(H)
   def f64 period=W * 0.625 * 0.4
   def f64 bw=W * 0.625 * 0.2
   def f64 t=_anim(sp.mod(phase, 1.0), mode)
   def list kt=[0.0, 0.1, 0.33, 0.66, 0.9, 1.0]
   def list px0=[0.5, 0.5, 1.0, 0.0, 0.5, 0.5]
   def list px1=[0.5, 0.5, 1.0 - 9.0 / 45.0, 9.0 / 45.0, 0.5, 0.5]
   def list px2=[0.5, 0.5, 9.0 / 45.0, 1.0 - 9.0 / 45.0, 0.5, 0.5]
   def list px3=[0.5, 0.5, 0.0, 1.0, 0.5, 0.5]
   def list pxv=[px0, px1, px2, px3]
   def int c=sp.fade(color, 1.0)
   def f64 left=0.0 - W * 0.5
   def f64 top=0.0 - radius
   if mode == 1 {
      def f64 px=(_kf(kt, px1, 6, t) - 0.5) * W
      for r in range(4) {
         _stripes(ctx, left, top + float(r) * rh, W, rh, px, period, bw, c)
      }
   } else {
      for r in range(4) {
         def f64 px=(_kf(kt, pxv[r], 6, t) - 0.5) * W
         _stripes(ctx, left, top + float(r) * rh, W, rh, px, period, bw, c)
      }
   }
}

;; SpinnerBarsRowDrop
fn _bars_row_drop(dict ctx,dict o) {
   def f64 radius=_r(ctx)
   def f64 phase=_phase(ctx,o)
   def int mode=_mode(o)
   def int color=int(ctx["color"])
   def f64 W=radius * 2.0
   def f64 H=W / 0.8
   def f64 rh=_rows4_rh(H)
   def f64 period=W * 0.4
   def f64 bw=W * 0.2
   def f64 ph=sp.mod(phase / 0.75, 2.0)
   def f64 t=_anim((ph <= 1.0) ? ph : 2.0 - ph, mode)
   def list kt=[0.0, 0.1, 0.25, 0.5, 0.75, 0.9, 1.0]
   def list py0=[0.0, 0.0, 0.0, 0.0, 0.0, 1.0, 1.0]
   def list py1=[0.0, 0.0, 0.0, 0.0, 1.0, 1.0, 1.0]
   def list py2=[0.0, 0.0, 0.0, 1.0, 1.0, 1.0, 1.0]
   def list py3=[0.0, 0.0, 1.0, 1.0, 1.0, 1.0, 1.0]
   def list pyv=[py0, py1, py2, py3]
   def int c=sp.fade(color, 1.0)
   def f64 left=0.0 - radius
   def f64 top=0.0 - H * 0.5
   if mode == 1 {
      def f64 band=_kf(kt, py0, 7, t) * rh
      for r in range(4) {
         _stripes(ctx, left, top + float(r) * rh - band, W, rh, 0.0, period, bw, c)
      }
   } else {
      for r in range(4) {
         def f64 band=_kf(kt, pyv[r], 7, t) * rh
         _stripes(ctx, left, top + band, W, rh, 0.0, period, bw, c)
      }
   }
}

;; SpinnerBarsZigzagRows
fn _bars_zigzag_rows(dict ctx,dict o) {
   def f64 radius=_r(ctx)
   def f64 phase=_phase(ctx,o)
   def int mode=_mode(o)
   def int color=int(ctx["color"])
   def f64 W=radius * 2.0
   def f64 H=W
   def f64 rh=_rows4_rh(H)
   def f64 period=W * 1.4 * (2.0 / 7.0)
   def f64 bw=W * 1.4 / 7.0
   def f64 t=_anim(sp.mod(phase / 0.75, 1.0), mode)
   def list kt=[0.0, 0.25, 0.5, 0.75, 1.0]
   def list px0=[0.0, 1.0, 1.0, 1.0, 1.0]
   def list px1=[1.0, 1.0, 0.0, 0.0, 0.0]
   def list px2=[0.0, 0.0, 0.0, 1.0, 1.0]
   def list px3=[1.0, 0.0, 1.0, 1.0, 0.0]
   def list pxv=[px0, px1, px2, px3]
   def int c=sp.fade(color, 1.0)
   def f64 left=0.0 - radius
   def f64 top=0.0 - radius
   if mode == 1 {
      def f64 align=_kf(kt, px0, 5, t)
      for r in range(4) {
         _stripes(ctx, left, top + float(r) * rh, W, rh, align * (W - bw), period, bw, c)
      }
   } else {
      for r in range(4) {
         _stripes(ctx, left, top + float(r) * rh, W, rh, _kf(kt, pxv[r], 5, t) * (W - bw), period, bw, c)
      }
   }
}

;; SpinnerBarsFillCascade
fn _bars_fill_cascade(dict ctx,dict o) {
   def f64 radius=_r(ctx)
   def f64 phase=_phase(ctx,o)
   def int mode=_mode(o)
   def int color=int(ctx["color"])
   def f64 W=radius * 2.0
   def f64 H=W
   def f64 rh=_rows4_rh(H)
   def f64 period=W * 1.4 * (2.0 / 7.0)
   def f64 bw=W * 1.4 / 7.0
   def f64 t=_anim(sp.mod(phase / 0.75, 1.0), mode)
   def list kt=[0.0, 0.05, 0.2, 0.4, 0.6, 0.8, 0.95, 1.0]
   def list px0=[0.0, 0.0, 0.5, 1.0, 1.0, 1.0, 1.0, 1.0]
   def list px1=[0.0, 0.0, 0.0, 0.5, 1.0, 1.0, 1.0, 1.0]
   def list px2=[0.0, 0.0, 0.0, 0.0, 0.5, 1.0, 1.0, 1.0]
   def list px3=[0.0, 0.0, 0.0, 0.0, 0.0, 0.5, 1.0, 1.0]
   def list pxv=[px0, px1, px2, px3]
   def int c=sp.fade(color, 1.0)
   def f64 left=0.0 - radius
   def f64 top=0.0 - radius
   if mode == 1 {
      def f64 align=_kf(kt, px0, 8, t)
      for r in range(4) {
         _stripes(ctx, left, top + float(r) * rh, W, rh, align * (W - bw), period, bw, c)
      }
   } else {
      for r in range(4) {
         _stripes(ctx, left, top + float(r) * rh, W, rh, _kf(kt, pxv[r], 8, t) * (W - bw), period, bw, c)
      }
   }
}

;; SpinnerBarsPingPongRows
fn _bars_ping_pong_rows(dict ctx,dict o) {
   def f64 radius=_r(ctx)
   def f64 phase=_phase(ctx,o)
   def int mode=_mode(o)
   def int color=int(ctx["color"])
   def f64 W=radius * 2.0
   def f64 H=W
   def f64 rh=_rows4_rh(H)
   def f64 period=W * 1.4 * (2.0 / 7.0)
   def f64 bw=W * 1.4 / 7.0
   def f64 t=_anim(sp.mod(phase / 0.75, 1.0), mode)
   def list px0=[0.0, 1.0]
   def list px1=[1.0, 0.0]
   def list px2=[0.0, 1.0]
   def list px3=[1.0, 0.0]
   def list pxv=[px0, px1, px2, px3]
   def list kt2=[0.0, 1.0]
   def int c=sp.fade(color, 1.0)
   def f64 left=0.0 - radius
   def f64 top=0.0 - radius
   if mode == 1 {
      def f64 align=_kf(kt2, px0, 2, t)
      for r in range(4) {
         _stripes(ctx, left, top + float(r) * rh, W, rh, align * (W - bw), period, bw, c)
      }
   } else {
      def f64 u=(t < 0.2) ? 0.0 : (t > 0.8) ? 1.0 : (t - 0.2) / 0.6
      for r in range(4) {
         _stripes(ctx, left, top + float(r) * rh, W, rh, _kf(kt2, pxv[r], 2, u) * (W - bw), period, bw, c)
      }
   }
}

;; SpinnerBarsWaveRowsWide
fn _bars_wave_rows_wide(dict ctx,dict o) {
   def f64 radius=_r(ctx)
   def f64 phase=_phase(ctx,o)
   def int mode=_mode(o)
   def int color=int(ctx["color"])
   def f64 H=radius * 2.0
   def f64 W=H * 1.4
   def f64 rh=_rows4_rh(H)
   def f64 period=W * 0.72 * 0.4
   def f64 bw=W * 0.72 * 0.2
   def f64 t=_anim(sp.mod(phase, 1.0), mode)
   def list kt=[0.0, 0.2, 0.4, 0.6, 0.8, 1.0]
   def list px0=[0.5, 0.5, 0.5, 0.5, 0.5, 0.5]
   def list px1=[0.5, 0.5, 1.0, 0.0, 0.5, 0.5]
   def list px2=[0.5, 0.5, 0.0, 1.0, 0.5, 0.5]
   def list px3=[0.5, 0.5, 0.5, 0.5, 0.5, 0.5]
   def list pxv=[px0, px1, px2, px3]
   def int c=sp.fade(color, 1.0)
   def f64 left=0.0 - W * 0.5
   def f64 top=0.0 - radius
   if mode == 1 {
      def f64 px=(_kf(kt, px1, 6, t) - 0.5) * W
      for r in range(4) {
         _stripes(ctx, left, top + float(r) * rh, W, rh, px, period, bw, c)
      }
   } else {
      for r in range(4) {
         def f64 px=(_kf(kt, pxv[r], 6, t) - 0.5) * W
         _stripes(ctx, left, top + float(r) * rh, W, rh, px, period, bw, c)
      }
   }
}

;; SpinnerBarsGridFade
fn _bars_grid_fade(dict ctx,dict o) {
   def f64 radius=_r(ctx)
   def f64 thickness=_th(o)
   def f64 phase=_phase(ctx,o)
   def int mode=_mode(o)
   def int color=int(ctx["color"])
   def f64 cell=(radius * 2.0) / 5.0
   def f64 dot_r=thickness * 0.5
   def f64 t=_anim(sp.mod(phase / 2.0, 1.0), mode)
   def list masks=[0x1FF, 0x0BF, 0x0B7, 0x077, 0x0EE, 0x1D9, 0x1B6, 0x16F, 0x1FD, 0x1FF]
   def int step=int(min(9,int(t*10.0)))
   def int mask_index=(mode == 1) ? (9 - step) : step
   _grid3(ctx, [0.0,0.0], cell, dot_r, sp.fade(color, 1.0), int(masks[mask_index]), [])
}

;; SpinnerBarsGridSpread
fn _bars_grid_spread(dict ctx,dict o) {
   def f64 radius=_r(ctx)
   def f64 thickness=_th(o)
   def f64 phase=_phase(ctx,o)
   def int mode=_mode(o)
   def int color=int(ctx["color"])
   def f64 cell=(radius * 2.0) / 5.0
   def f64 dot_r=thickness * 0.5
   def f64 spread_u=(2.0 / 15.0) * thickness
   def f64 t=_anim(sp.mod(phase / 2.0, 1.0), mode)
   def list spread_mask=[0x000, 0x124, 0x092, 0x049, 0x092, 0x124, 0x248, 0x091, 0x122, 0x000]
   def int step=int(min(9,int(t*10.0)))
   def int mask_index=(mode == 1) ? (9 - step) : step
   mut list spread=[0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0]
   def int m=int(spread_mask[mask_index])
   for i in range(9) {
      if (m & (1 << i)) != 0 {
         spread[i]=spread_u
      }
   }
   _grid3(ctx, [0.0,0.0], cell, dot_r, sp.fade(color, 1.0), 0x1FF, spread)
}

;; SpinnerBarsStretch
fn _bars_stretch(dict ctx,dict o) {
   def f64 radius=_r(ctx)
   def f64 thickness=_th(o)
   def f64 phase=_phase(ctx,o)
   def int mode=_mode(o)
   def int color=int(ctx["color"])
   def f64 W=radius * 2.0
   def f64 H=W
   def f64 halfH=H * 0.5
   def f64 hw=thickness * 0.5
   def list cx=[0.0 - 0.4 * W, 0.0, 0.0 + 0.4 * W]
   def f64 ph=sp.mod(phase, 2.0)
   def f64 t=_anim((ph <= 1.0) ? ph : 2.0 - ph, mode)
   def list kt=[0.0, 0.1, 0.9, 1.0]
   def list hf=[0.0, 0.0, 1.0, 1.0]
   def int c=sp.fade(color, 1.0)
   for i in range(3) {
      def f64 ti=(mode == 1) ? sp.mod(t + float(i) / 3.0, 1.0) : t
      def f64 f=_kf(kt, hf, 4, ti)
      def f64 hh=hw + f * (halfH - hw)
      _capsule(ctx, float(cx[i]), 0.0, hh, hw, c)
   }
}

;; SpinnerBarsStretchSeq
fn _bars_stretch_seq(dict ctx,dict o) {
   def f64 radius=_r(ctx)
   def f64 thickness=_th(o)
   def f64 phase=_phase(ctx,o)
   def int mode=_mode(o)
   def int color=int(ctx["color"])
   def f64 W=radius * 2.0
   def f64 H=W
   def f64 halfH=H * 0.5
   def f64 hw=thickness * 0.5
   def list cx=[0.0 - 0.4 * W, 0.0, 0.0 + 0.4 * W]
   def f64 ph=sp.mod(phase, 2.0)
   def f64 t=_anim((ph <= 1.0) ? ph : 2.0 - ph, mode)
   def list kt=[0.0, 0.25, 0.5, 0.75, 0.95, 1.0]
   def list h0=[0.0, 0.0, 1.0, 1.0, 1.0, 1.0]
   def list h1=[0.0, 0.0, 0.0, 1.0, 1.0, 1.0]
   def list h2=[0.0, 0.0, 0.0, 0.0, 1.0, 1.0]
   def list hv=[h0, h1, h2]
   def int c=sp.fade(color, 1.0)
   for i in range(3) {
      def int bi=(mode == 1) ? (2 - i) : i
      def f64 f=_kf(kt, hv[bi], 6, t)
      def f64 hh=hw + f * (halfH - hw)
      _capsule(ctx, float(cx[i]), 0.0, hh, hw, c)
   }
}

;; SpinnerBarsBounceBall
fn _bars_bounce_ball(dict ctx,dict o) {
   def f64 radius=_r(ctx)
   def f64 thickness=_th(o)
   def f64 phase=_phase(ctx,o)
   def int mode=_mode(o)
   def int color=int(ctx["color"])
   def int num_segments=_n(radius)
   def f64 W=radius * 2.0
   def f64 H=W * 0.65
   def f64 hw=thickness * 0.5
   def f64 left=0.0 - W * 0.5
   def f64 top=0.0 - H * 0.5
   def f64 barTop=top + 0.45 * H
   def f64 barBot=top + H
   def list cx=[left + hw, 0.0, left + W - hw]
   def int c=sp.fade(color, 1.0)
   for i in range(3) {
      _v(ctx, float(cx[i]), barTop, barBot, hw, c)
   }
   def f64 time=phase
   def f64 txph=sp.mod(time / 1.5, 2.0)
   mut f64 tx=(txph <= 1.0) ? txph : 2.0 - txph
   if mode == 2 {
      tx = 1.0 - tx
   }
   def f64 bxc=left + hw + tx * (W - thickness)
   def f64 bouncePeriod=(mode == 1) ? 1.5 : 0.75
   def f64 arch=abs(sin(time / bouncePeriod * PI))
   def f64 restY=barTop - hw
   def f64 topY=top + hw
   def f64 byc=restY - arch * (restY - topY)
   _dot(ctx, _pt(bxc, byc), hw, c, num_segments)
}

;; SpinnerBarsKnockDots
fn _bars_knock_dots(dict ctx,dict o) {
   def f64 radius=_r(ctx)
   def f64 thickness=_th(o)
   def f64 phase=_phase(ctx,o)
   def int mode=_mode(o)
   def int color=int(ctx["color"])
   def int num_segments=_n(radius)
   def f64 W=radius * 2.0
   def f64 H=W * 0.5
   def f64 left=0.0 - W * 0.5
   def f64 top=0.0 - H * 0.5
   def f64 rdot=thickness * 0.5
   def f64 bw=thickness
   def f64 bh=H * 0.6
   def list dcx=[left + rdot, 0.0, left + W - rdot]
   def f64 dotY=top + rdot
   def f64 dropY=top + H - rdot
   def int c=sp.fade(color, 1.0)
   def f64 time=phase
   def f64 txph=sp.mod(time, 2.0)
   mut f64 tx=(txph <= 1.0) ? txph : 2.0 - txph
   if mode == 2 {
      tx = 1.0 - tx
   }
   def list centers=[0.0, 0.5, 1.0]
   def f64 halfw=0.12
   for i in range(3) {
      def f64 d=abs(tx - float(centers[i]))
      def f64 drop=(d < halfw) ? (1.0 - d / halfw) : 0.0
      if mode == 1 {
         _dot(ctx, _pt(float(dcx[i]), dotY), rdot * (1.0 + 0.9 * drop), c, num_segments)
      } else {
         _dot(ctx, _pt(float(dcx[i]), dotY + drop * (dropY - dotY)), rdot, c, num_segments)
      }
   }
   def f64 bxc=left + rdot + tx * (W - bw)
   def f64 hgt=abs(sin(time / 0.5 * PI))
   def f64 barCY=dotY - hgt * 0.35 * H
   _rect(ctx, _pt(bxc - bw * 0.5, barCY - bh * 0.5), _pt(bxc + bw * 0.5, barCY + bh * 0.5), c)
}

;; SpinnerBarsStaircase
fn _bars_staircase(dict ctx,dict o) {
   def f64 radius=_r(ctx)
   def f64 thickness=_th(o)
   def f64 phase=_phase(ctx,o)
   def int mode=_mode(o)
   def int color=int(ctx["color"])
   def int num_segments=_n(radius)
   def f64 W=radius * 2.0
   def f64 H=W * 0.75
   def f64 hw=thickness * 0.5
   def f64 left=0.0 - W * 0.5
   def f64 top=0.0 - H * 0.5
   def f64 bot=top + H
   def list cx=[left + hw, 0.0, left + W - hw]
   def list hf=[1.0, 2.0 / 3.0, 1.0 / 3.0]
   def int c=sp.fade(color, 1.0)
   for i in range(3) {
      _v(ctx, float(cx[i]), bot - float(hf[i]) * H, bot, hw, c)
   }
   def f64 time=phase
   mut f64 p=sp.mod(time / 2.0, 1.0)
   if mode == 2 {
      p = 1.0 - p
   }
   def f64 bx=(left - 1.5 * thickness) + p * (W + 3.0 * thickness)
   def f64 yBase=top + (p * 1.0 - 0.27) * H + hw
   def f64 n=(mode == 1) ? 3.0 : 4.0
   def f64 arch=abs(sin(p * n * PI))
   def f64 by=yBase - arch * 0.3 * H
   _dot(ctx, _pt(bx, by), hw, c, num_segments)
}

;; SpinnerBarsKnockAway
fn _bars_knock_away(dict ctx,dict o) {
   def f64 radius=_r(ctx)
   def f64 thickness=_th(o)
   def f64 phase=_phase(ctx,o)
   def int mode=_mode(o)
   def int color=int(ctx["color"])
   def int num_segments=_n(radius)
   def f64 W=radius * 2.0
   def f64 H=W * 0.5
   def f64 left=0.0 - W * 0.5
   def f64 top=0.0 - H * 0.5
   def f64 rdot=thickness * 0.5
   def f64 bw=thickness
   def f64 bh=H * 0.6
   def list dcx=[left + rdot, 0.0, left + W - rdot]
   def f64 dotY=top + rdot
   def f64 dropY=top + H - rdot
   def int c=sp.fade(color, 1.0)
   def f64 time=phase
   mut f64 p=sp.mod(time / 1.5, 1.0)
   if mode == 2 {
      p = 1.0 - p
   }
   def f64 hwp=0.08
   def f64 d0=abs(p - 0.33) < hwp ? 1.0 - abs(p - 0.33) / hwp : 0.0
   def f64 d1=abs(p - 0.66) < hwp ? 1.0 - abs(p - 0.66) / hwp : 0.0
   _dot(ctx, _pt(float(dcx[0]), dotY + d0 * (dropY - dotY)), rdot, c, num_segments)
   _dot(ctx, _pt(float(dcx[1]), dotY + d1 * (dropY - dotY)), rdot, c, num_segments)
   if mode == 1 {
      def f64 d2=abs(p - 0.95) < hwp ? 1.0 - abs(p - 0.95) / hwp : 0.0
      _dot(ctx, _pt(float(dcx[2]), dotY + d2 * (dropY - dotY)), rdot, c, num_segments)
   } else {
      def f64 k2=(p > 0.8) ? sin((p - 0.8) / 0.2 * PI) : 0.0
      _dot(ctx, _pt(float(dcx[2]) + k2 * 0.6 * W, dotY), rdot, c, num_segments)
   }
   def f64 bxc=left + (- 0.3 + p * 1.2) * W
   def f64 arch=abs(sin(p * 3.0 * PI))
   mut f64 by=dotY - arch * 0.35 * H
   if mode != 1 && p > 0.9 {
      by += (p - 0.9) / 0.1 * 0.9 * H
   }
   _rect(ctx, _pt(bxc - bw * 0.5, by - bh * 0.5), _pt(bxc + bw * 0.5, by + bh * 0.5), c)
}

;; SpinnerBarsGates
fn _bars_gates(dict ctx,dict o) {
   def f64 radius=_r(ctx)
   def f64 thickness=_th(o)
   def f64 phase=_phase(ctx,o)
   def int mode=_mode(o)
   def int color=int(ctx["color"])
   def int num_segments=_n(radius)
   def f64 W=radius * 2.0
   def f64 H=W
   def f64 hw=thickness * 0.5
   def f64 left=0.0 - W * 0.5
   def f64 top=0.0 - H * 0.5
   def f64 bot=top + H
   def list cx=[left + hw, 0.0, left + W - hw]
   def list ccen=[0.2, 0.4, 0.6]
   def int c=sp.fade(color, 1.0)
   def f64 time=phase
   mut f64 p=sp.mod(time, 1.0)
   if mode == 2 {
      p = 1.0 - p
   }
   for i in range(3) {
      def f64 d=abs(p - float(ccen[i]))
      def f64 sh=(d < 0.22) ? (1.0 - d / 0.22) : 0.0
      def f64 barH=(0.5 - sh * 0.2) * H
      _v(ctx, float(cx[i]), top, top + barH, hw, c)
      _v(ctx, float(cx[i]), bot - barH, bot, hw, c)
   }
   def list kt=[0.0, 0.2, 0.4, 0.6, 0.8, 1.0]
   def list bxv=[- 0.12, 0.1, 0.5, 0.9, 1.12, 1.12]
   def f64 bx=left + _kf(kt, bxv, 6, p) * W
   mut f64 by=0.0
   if mode == 1 {
      by += sin(p * 3.0 * PI) * 0.12 * H
   }
   _dot(ctx, _pt(bx, by), hw, c, num_segments)
}

;; SpinnerBarsCapture
fn _bars_capture(dict ctx,dict o) {
   def f64 radius=_r(ctx)
   def f64 thickness=_th(o)
   def f64 phase=_phase(ctx,o)
   def int mode=_mode(o)
   def int color=int(ctx["color"])
   def int num_segments=_n(radius)
   def f64 W=radius * 2.0
   def f64 H=W
   def f64 hw=thickness * 0.5
   def f64 left=0.0 - W * 0.5
   def f64 top=0.0 - H * 0.5
   def f64 bot=top + H
   def list cx=[left + hw, 0.0, left + W - hw]
   def int c=sp.fade(color, 1.0)
   def f64 time=phase
   mut f64 p=sp.mod(time / 2.0, 1.0)
   if mode == 2 {
      p = 1.0 - p
   }
   def list kt0=[0.0, 0.1, 0.5, 0.66, 1.0]
   def list sv0=[0.0, 1.0, 1.0, 0.0, 0.0]
   def list kt1=[0.0, 0.27, 0.33, 0.66, 0.83, 1.0]
   def list sv1=[0.0, 0.0, 1.0, 1.0, 0.0, 0.0]
   def list sh=[_kf(kt0, sv0, 5, p), _kf(kt1, sv1, 6, p), 0.0]
   for i in range(3) {
      def f64 barH=(0.5 - float(sh[i]) * 0.2) * H
      _v(ctx, float(cx[i]), top, top + barH, hw, c)
      _v(ctx, float(cx[i]), bot - barH, bot, hw, c)
   }
   def list ktb=[0.0, 0.2, 0.4, 1.0]
   def list bxv=[- 0.12, 0.1, 0.5, 0.5]
   def f64 bx=left + _kf(ktb, bxv, 4, p) * W
   mut f64 rb=hw
   if mode == 1 && p > 0.4 {
      rb = hw * (1.0 + 0.4 * abs(sin((p - 0.4) * 5.0 * PI)))
   }
   _dot(ctx, _pt(bx, 0.0), rb, c, num_segments)
}

;; SpinnerBarsEscape
fn _bars_escape(dict ctx,dict o) {
   def f64 radius=_r(ctx)
   def f64 thickness=_th(o)
   def f64 phase=_phase(ctx,o)
   def int mode=_mode(o)
   def int color=int(ctx["color"])
   def int num_segments=_n(radius)
   def f64 W=radius * 2.0
   def f64 H=W
   def f64 hw=thickness * 0.5
   def f64 left=0.0 - W * 0.5
   def f64 top=0.0 - H * 0.5
   def f64 bot=top + H
   def list cx=[left + hw, 0.0, left + W - hw]
   def int c=sp.fade(color, 1.0)
   def f64 time=phase
   mut f64 p=sp.mod(time / 2.0, 1.0)
   if mode == 2 {
      p = 1.0 - p
   }
   def list kt0=[0.0, 0.1, 0.5, 0.66, 1.0]
   def list sv0=[0.0, 1.0, 1.0, 0.0, 0.0]
   def list kt1=[0.0, 0.27, 0.33, 0.66, 0.83, 1.0]
   def list sv1=[0.0, 0.0, 1.0, 1.0, 0.0, 0.0]
   def list sh=[_kf(kt0, sv0, 5, p), _kf(kt1, sv1, 6, p), 0.0]
   for i in range(3) {
      def f64 barH=(0.5 - float(sh[i]) * 0.2) * H
      _v(ctx, float(cx[i]), top, top + barH, hw, c)
      _v(ctx, float(cx[i]), bot - barH, bot, hw, c)
   }
   def list ktb=[0.0, 0.2, 0.4, 0.7, 0.8, 0.85, 1.0]
   def list bxv=[- 0.12, 0.1, 0.5, 0.5, 0.3, 0.3, 0.3]
   def f64 bx=left + _kf(ktb, bxv, 7, p) * W
   def f64 dir=(mode == 1) ? 1.0 : - 1.0
   def f64 by=0.0 + ((p > 0.85) ? (p - 0.85) / 0.15 * 0.7 * H * dir : 0.0)
   _dot(ctx, _pt(bx, by), hw, c, num_segments)
}

;; SpinnerBarsDevour
fn _bars_devour(dict ctx,dict o) {
   def f64 radius=_r(ctx)
   def f64 thickness=_th(o)
   def f64 phase=_phase(ctx,o)
   def int mode=_mode(o)
   def int color=int(ctx["color"])
   def int num_segments=_n(radius)
   def f64 W=radius * 3.2
   def f64 H=radius * 1.4
   def f64 hw=thickness * 0.5
   def int c=sp.fade(color, 1.0)
   def f64 time=phase
   mut f64 p=sp.mod(time / 3.0, 1.0)
   if mode == 2 {
      p = 1.0 - p
   }
   def list ktbar=[0.0, 0.1, 0.2, 0.7, 0.85, 1.0]
   def list barxv=[- 0.55, - 0.55, 0.0, 0.0, - 0.55, - 0.55]
   def f64 barx=0.0 + _kf(ktbar, barxv, 6, p) * W
   def f64 barhh=0.25 * H
   _rect(ctx, _pt(barx - hw, 0.0 - barhh), _pt(barx + hw, 0.0 + barhh), c)
   def list ktbx=[0.0, 0.1, 0.2, 0.7, 0.85, 0.87, 1.0]
   def list bxv0=[0.0, 0.0, 0.28, 0.28, - 0.71, - 0.71, 0.0]
   def list bxv1=[0.0, 0.0, 0.28, 0.28, 0.0, 0.0, 0.0]
   def f64 bx=0.0 + _kf(ktbx,_choose(mode==1,bxv1,bxv0),7,p) * W
   def list kts=[0.0, 0.48, 0.5, 0.58, 0.6, 0.85, 0.87, 1.0]
   def list sv=[1.0, 1.0, 1.5, 1.5, 2.0, 2.0, 1.0, 1.0]
   def f64 scale=_kf(kts, sv, 8, p)
   def list ktd1=[0.0, 0.4, 0.48, 0.5, 1.0]
   def list dv1=[0.857, 0.857, 0.114, 0.0, 0.0]
   def list ktd2=[0.0, 0.5, 0.58, 0.6, 1.0]
   def list dv2=[0.857, 0.857, 0.114, 0.0, 0.0]
   def f64 d1=_kf(ktd1, dv1, 5, p)
   def f64 d2=_kf(ktd2, dv2, 5, p)
   if d1 > 0.01 {
      _dot(ctx, _pt(bx + d1 * W, 0.0), hw, c, num_segments)
   }
   if d2 > 0.01 {
      _dot(ctx, _pt(bx + d2 * W, 0.0), hw, c, num_segments)
   }
   _dot(ctx, _pt(bx, 0.0), hw * scale, c, num_segments)
}

;; SpinnerBarsLift
fn _bars_lift(dict ctx,dict o) {
   def f64 radius=_r(ctx)
   def f64 thickness=_th(o)
   def f64 phase=_phase(ctx,o)
   def int mode=_mode(o)
   def int color=int(ctx["color"])
   def f64 W=radius * 2.0
   def f64 H=W
   def f64 hw=thickness * 0.5
   def f64 left=0.0 - W * 0.5
   def f64 top=0.0 - H * 0.5
   def list cx=[left + hw, 0.0, left + W - hw]
   def f64 barH=0.5 * H + thickness
   def int c=sp.fade(color, 1.0)
   def f64 ph=sp.mod(phase, 2.0)
   def f64 t=_anim((ph <= 1.0) ? ph : 2.0 - ph, mode)
   def list kt0=[0.0, 0.1, 0.25, 0.5, 1.0]
   def list v0=[1.0, 1.0, 0.5, 0.0, 0.0]
   def list kt1=[0.0, 0.25, 0.5, 0.75, 1.0]
   def list v1=[1.0, 1.0, 0.5, 0.0, 0.0]
   def list kt2=[0.0, 0.5, 0.75, 0.9, 1.0]
   def list v2=[1.0, 1.0, 0.5, 0.0, 0.0]
   def list kts=[kt0, kt1, kt2]
   def list vys=[v0, v1, v2]
   for i in range(3) {
      def int bi=(mode == 1) ? (2 - i) : i
      def f64 vy=_kf(kts[bi], vys[bi], 5, t)
      def f64 y0=top + vy * (H - barH)
      _rect(ctx, _pt(float(cx[i]) - hw, y0), _pt(float(cx[i]) + hw, y0 + barH), c, hw)
   }
}

;; SpinnerBarsGapSlide
fn _bars_gap_slide(dict ctx,dict o) {
   def f64 radius=_r(ctx)
   def f64 thickness=_th(o)
   def f64 phase=_phase(ctx,o)
   def int mode=_mode(o)
   def int color=int(ctx["color"])
   def f64 W=radius * 2.0
   def f64 H=W
   def f64 hw=thickness * 0.5
   def f64 left=0.0 - W * 0.5
   def list cx=[left + hw, 0.0, left + W - hw]
   def f64 barH=0.5 * H + thickness
   def f64 barTop=0.0 - barH * 0.5
   def f64 barBot=0.0 + barH * 0.5
   def int c=sp.fade(color, 1.0)
   def f64 ph=sp.mod(phase, 2.0)
   def f64 t=_anim((ph <= 1.0) ? ph : 2.0 - ph, mode)
   def list kt=[0.0, 0.2, 0.4, 0.6, 0.8, 1.0]
   def list g0=[0.5, 1.0, 0.0, 0.5, 0.5, 0.5]
   def list g1=[0.5, 0.5, 1.0, 0.0, 0.5, 0.5]
   def list g2=[0.5, 0.5, 0.5, 1.0, 0.0, 0.5]
   def list gv=[g0, g1, g2]
   for i in range(3) {
      def int vi=mode==1 ? 0 : i
      def f64 gf=_kf(kt,gv[vi],6,t)
      def f64 gy=barTop + hw + gf * (barH - 2.0 * hw)
      if gy - hw - barTop > 1.0 {
         _rect(ctx, _pt(float(cx[i]) - hw, barTop), _pt(float(cx[i]) + hw, gy - hw), c, hw)
      }
      if barBot - (gy + hw) > 1.0 {
         _rect(ctx, _pt(float(cx[i]) - hw, gy + hw), _pt(float(cx[i]) + hw, barBot), c, hw)
      }
   }
}

;; SpinnerBarsConverge
fn _bars_converge(dict ctx,dict o) {
   def f64 radius=_r(ctx)
   def f64 thickness=_th(o)
   def f64 phase=_phase(ctx,o)
   def int mode=_mode(o)
   def int color=int(ctx["color"])
   def int num_segments=_n(radius)
   def f64 W=radius * 2.0
   def f64 H=W
   def f64 hw=thickness * 0.5
   def f64 left=0.0 - W * 0.5
   def f64 top=0.0 - H * 0.5
   def f64 bot=top + H
   def list cx=[left + hw, 0.0, left + W - hw]
   def f64 barhh=0.15 * H
   def f64 dotR=hw
   def int c=sp.fade(color, 1.0)
   def f64 ph=sp.mod(phase, 2.0)
   def f64 t=_anim((ph <= 1.0) ? ph : 2.0 - ph, mode)
   def list kt=[0.0, 0.2, 0.4, 0.6, 0.8, 1.0]
   def list c0=[0.0, 1.0, 1.0, 0.0, 0.0, 0.0]
   def list c1=[0.0, 0.0, 1.0, 1.0, 0.0, 0.0]
   def list c2=[0.0, 0.0, 0.0, 1.0, 1.0, 0.0]
   def list cv=[c0, c1, c2]
   for i in range(3) {
      def int vi=mode==1 ? 0 : i
      def f64 cf=_kf(kt,cv[vi],6,t)
      def f64 barCY=(top + barhh) + cf * (0.0 - (top + barhh))
      def f64 dotCY=(bot - dotR) + cf * ((0.0 + barhh + dotR) - (bot - dotR))
      _rect(ctx, _pt(float(cx[i]) - hw, barCY - barhh), _pt(float(cx[i]) + hw, barCY + barhh), c, hw)
      _dot(ctx, _pt(float(cx[i]), dotCY), dotR, c, num_segments)
   }
}

;; SpinnerBarsSwapEnds
fn _bars_swap_ends(dict ctx,dict o) {
   def f64 radius=_r(ctx)
   def f64 thickness=_th(o)
   def f64 phase=_phase(ctx,o)
   def int mode=_mode(o)
   def int color=int(ctx["color"])
   def int num_segments=_n(radius)
   def f64 W=radius * 2.0
   def f64 H=W
   def f64 hw=thickness * 0.5
   def f64 left=0.0 - W * 0.5
   def f64 top=0.0 - H * 0.5
   def f64 bot=top + H
   def list cx=[left + hw, 0.0, left + W - hw]
   def f64 barhh=0.19 * H
   def f64 dotR=hw
   def int c=sp.fade(color, 1.0)
   def f64 ph=sp.mod(phase, 2.0)
   def f64 t=_anim((ph <= 1.0) ? ph : 2.0 - ph, mode)
   def list kt=[0.0, 0.1, 0.33, 0.66, 0.9, 1.0]
   def list s0=[0.0, 0.0, 1.0, 1.0, 1.0, 1.0]
   def list s1=[0.0, 0.0, 0.0, 1.0, 1.0, 1.0]
   def list s2=[0.0, 0.0, 0.0, 0.0, 1.0, 1.0]
   def list sv=[s0, s1, s2]
   for i in range(3) {
      def int vi=mode==1 ? 0 : i
      def f64 sf=_kf(kt,sv[vi],6,t)
      def f64 barCY=(top + barhh) + sf * ((bot - barhh) - (top + barhh))
      def f64 dotCY=(bot - dotR) + sf * ((top + dotR) - (bot - dotR))
      _rect(ctx, _pt(float(cx[i]) - hw, barCY - barhh), _pt(float(cx[i]) + hw, barCY + barhh), c, hw)
      _dot(ctx, _pt(float(cx[i]), dotCY), dotR, c, num_segments)
   }
}

;; SpinnerBarsRelay
fn _bars_relay(dict ctx,dict o) {
   def f64 radius=_r(ctx)
   def f64 thickness=_th(o)
   def f64 phase=_phase(ctx,o)
   def int mode=_mode(o)
   def int color=int(ctx["color"])
   def int num_segments=_n(radius)
   def f64 W=radius * 2.0
   def f64 H=W
   def f64 hw=thickness * 0.5
   def f64 left=0.0 - W * 0.5
   def f64 top=0.0 - H * 0.5
   def list cx=[left + hw, 0.0, left + W - hw]
   def f64 bh=0.375 * H
   def f64 dotR=hw
   def int c=sp.fade(color, 1.0)
   def f64 time=phase
   mut f64 p=sp.mod(time / 2.0, 1.0)
   if mode == 2 {
      p = 1.0 - p
   }
   def list kt=[0.0, 0.1111, 0.2222, 0.3333, 0.4444, 0.5555, 0.6666, 0.7777, 0.8888, 1.0]
   def list b0=[0.0, 0.8, 0.8, 0.8, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0]
   def list b1=[0.0, 0.0, 0.8, 0.8, 0.8, 0.0, 0.0, 0.0, 0.0, 0.0]
   def list b2=[0.0, 0.0, 0.0, 0.8, 0.8, 0.8, 0.0, 0.0, 0.0, 0.0]
   def list d0=[0.8, 0.8, 0.8, 0.8, 0.375, 0.375, 0.375, 0.8, 0.8, 0.8]
   def list d1=[0.8, 0.8, 0.8, 0.8, 0.8, 0.375, 0.375, 0.375, 0.8, 0.8]
   def list d2=[0.8, 0.8, 0.8, 0.8, 0.8, 0.8, 0.375, 0.375, 0.375, 0.8]
   def list bv=[b0, b1, b2]
   def list dv=[d0, d1, d2]
   for i in range(3) {
      def int ci=(mode == 1) ? (2 - i) : i
      def f64 bfrac=_kf(kt, bv[ci], 10, p)
      def f64 dfrac=_kf(kt, dv[ci], 10, p)
      def f64 barTopY=top + bfrac * H
      _rect(ctx, _pt(float(cx[i]) - hw, barTopY), _pt(float(cx[i]) + hw, barTopY + bh), c, hw)
      _dot(ctx, _pt(float(cx[i]), top + dfrac * H + dotR), dotR, c, num_segments)
   }
}

;; SpinnerBarsPush
fn _bars_push(dict ctx,dict o) {
   def f64 radius=_r(ctx)
   def f64 thickness=_th(o)
   def f64 phase=_phase(ctx,o)
   def int mode=_mode(o)
   def int color=int(ctx["color"])
   def int num_segments=_n(radius)
   def f64 W=radius * 2.0
   def f64 H=W
   def f64 hw=thickness * 0.5
   def f64 left=0.0 - W * 0.5
   def list cx=[left + hw, 0.0, left + W - hw]
   def f64 barhh=0.15 * H
   def f64 dotR=hw
   def int c=sp.fade(color, 1.0)
   def f64 ph=sp.mod(phase, 2.0)
   def f64 t=_anim((ph <= 1.0) ? ph : 2.0 - ph, mode)
   def list kt=[0.0, 0.05, 0.1667, 0.3333, 0.5, 0.6667, 0.8333, 0.95, 1.0]
   def list b0=[0.0, 0.0, 0.0, 0.25, 0.25, 0.25, 0.25, 0.25, 0.25]
   def list b1=[0.0, 0.0, 0.0, 0.0, 0.0, 0.25, 0.25, 0.25, 0.25]
   def list b2=[0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.25, 0.25]
   def list dm0=[- 0.4, - 0.4, - 0.25, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0]
   def list dm1=[- 0.4, - 0.4, - 0.4, - 0.4, - 0.25, 0.0, 0.0, 0.0, 0.0]
   def list dm2=[- 0.4, - 0.4, - 0.4, - 0.4, - 0.4, - 0.4, - 0.25, 0.0, 0.0]
   def list bv=[b0, b1, b2]
   def list dv=[dm0, dm1, dm2]
   for i in range(3) {
      def int ci=(mode == 1) ? (2 - i) : i
      def f64 bco=_kf(kt, bv[ci], 9, t)
      def f64 dco=_kf(kt, dv[ci], 9, t)
      def f64 barCY=0.0 + bco * H
      _rect(ctx, _pt(float(cx[i]) - hw, barCY - barhh), _pt(float(cx[i]) + hw, barCY + barhh), c, hw)
      _dot(ctx, _pt(float(cx[i]), 0.0 + dco * H), dotR, c, num_segments)
   }
}

;; SpinnerBarsPushWave
fn _bars_push_wave(dict ctx,dict o) {
   def f64 radius=_r(ctx)
   def f64 thickness=_th(o)
   def f64 phase=_phase(ctx,o)
   def int mode=_mode(o)
   def int color=int(ctx["color"])
   def int num_segments=_n(radius)
   def f64 W=radius * 2.0
   def f64 H=W
   def f64 hw=thickness * 0.5
   def f64 left=0.0 - W * 0.5
   def list cx=[left + hw, 0.0, left + W - hw]
   def f64 barhh=0.15 * H
   def f64 dotR=hw
   def int c=sp.fade(color, 1.0)
   def f64 time=phase
   mut f64 p=sp.mod(time, 1.0)
   if mode == 2 {
      p = 1.0 - p
   }
   def list kt=[0.0, 0.05, 0.125, 0.25, 0.375, 0.5, 0.625, 0.75, 0.875, 0.95, 1.0]
   def list b0=[0.0, 0.0, 0.0, 0.25, 0.25, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0]
   def list b1=[0.0, 0.0, 0.0, 0.0, 0.0, 0.25, 0.25, 0.0, 0.0, 0.0, 0.0]
   def list b2=[0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.25, 0.25, 0.0, 0.0]
   def list dm0=[- 0.4, - 0.4, - 0.25, 0.0, 0.0, - 0.4, - 0.4, - 0.4, - 0.4, - 0.4, - 0.4]
   def list dm1=[- 0.4, - 0.4, - 0.4, - 0.4, - 0.25, 0.0, 0.0, - 0.4, - 0.4, - 0.4, - 0.4]
   def list dm2=[- 0.4, - 0.4, - 0.4, - 0.4, - 0.4, - 0.4, - 0.25, 0.0, 0.0, - 0.4, - 0.4]
   def list bv=[b0, b1, b2]
   def list dv=[dm0, dm1, dm2]
   for i in range(3) {
      def int ci=(mode == 1) ? (2 - i) : i
      def f64 bco=_kf(kt, bv[ci], 11, p)
      def f64 dco=_kf(kt, dv[ci], 11, p)
      def f64 barCY=0.0 + bco * H
      _rect(ctx, _pt(float(cx[i]) - hw, barCY - barhh), _pt(float(cx[i]) + hw, barCY + barhh), c, hw)
      _dot(ctx, _pt(float(cx[i]), 0.0 + dco * H), dotR, c, num_segments)
   }
}

;; SpinnerBarsGather
fn _bars_gather(dict ctx,dict o) {
   def f64 radius=_r(ctx)
   def f64 thickness=_th(o)
   def f64 phase=_phase(ctx,o)
   def int mode=_mode(o)
   def int color=int(ctx["color"])
   def int num_segments=_n(radius)
   def f64 W=radius * 2.0
   def f64 hw=thickness * 0.5
   def f64 halfLen=0.2 * W
   def f64 outDist=0.85 * W
   def f64 centerR=0.15 * W
   def int c=sp.fade(color, 1.0)
   def f64 time=phase
   mut f64 p=sp.mod(time / 1.5, 1.0)
   if mode == 2 {
      p = 1.0 - p
   }
   def list ktg=[0.0, 0.3, 0.7, 1.0]
   def list gv=[0.0, 1.0, 1.0, 0.0]
   def f64 g=_kf(ktg, gv, 4, p)
   def list ktr=[0.0, 0.4, 0.6, 1.0]
   def list rv=[0.0, 0.0, 1.0, 1.0]
   def f64 rot=_kf(ktr, rv, 4, p) * (PI * 0.5) * (mode == 1 ? - 1.0 : 1.0)
   def f64 ca=cos(rot)
   def f64 sa=sin(rot)
   _dot(ctx, [0.0,0.0], centerR, c, num_segments)
   def list dirx=[0.0, 0.0, - 1.0, 1.0]
   def list diry=[- 1.0, 1.0, 0.0, 0.0]
   for i in range(4) {
      def f64 ox=float(dirx[i]) * outDist * (1.0 - g)
      def f64 oy=float(diry[i]) * outDist * (1.0 - g)
      def f64 wx=0.0 + ox * ca - oy * sa
      def f64 wy=0.0 + ox * sa + oy * ca
      def bool vertical=(i < 2)
      _rrect(ctx, wx, wy, vertical ? hw : halfLen, vertical ? halfLen : hw, ca, sa, c)
   }
}

;; SpinnerBarsSplit
fn _bars_split(dict ctx,dict o) {
   def f64 radius=_r(ctx)
   def f64 thickness=_th(o)
   def f64 phase=_phase(ctx,o)
   def int mode=_mode(o)
   def int color=int(ctx["color"])
   def int num_segments=_n(radius)
   def f64 W=radius * 2.0
   def f64 H=W
   def f64 hw=thickness * 0.5
   def f64 halfLen=0.2 * W
   def f64 centerR=0.125 * W
   def int c=sp.fade(color, 1.0)
   def f64 time=phase
   def f64 phs=sp.mod(time / 0.5, 2.0)
   def f64 ts=(phs <= 1.0) ? phs : 2.0 - phs
   def list kt=[0.0, 0.1, 0.8, 1.0]
   def list sv=[0.0, 0.0, 1.0, 1.0]
   def f64 s=_kf(kt, sv, 4, ts)
   mut f64 rot=0.0
   if mode == 1 {
      rot = sp.mod(time / 4.0, 1.0) * 2.0 * PI
   } else {
      rot = float((int((sp.mod(time / 4.0, 1.0) * 4.0)))) * (PI * 0.5)
   }
   if mode == 2 {
      rot = - rot
   }
   def f64 ca=cos(rot)
   def f64 sa=sin(rot)
   def f64 dx=- 0.4 * H * (1.0 - s)
   _dot(ctx, _pt(0.0 - dx * sa, 0.0 + dx * ca), centerR, c, num_segments)
   def f64 bxo=0.2 * W + s * (0.7 * W)
   for i in range(2) {
      def f64 ox=(i == 0) ? - bxo : bxo
      def f64 wx=0.0 + ox * ca
      def f64 wy=0.0 + ox * sa
      _rrect(ctx, wx, wy, halfLen, hw, ca, sa, c)
   }
}

;; SpinnerBarsSlot
fn _bars_slot(dict ctx,dict o) {
   def f64 radius=_r(ctx)
   def f64 thickness=_th(o)
   def f64 phase=_phase(ctx,o)
   def int mode=_mode(o)
   def int color=int(ctx["color"])
   def int num_segments=_n(radius)
   def f64 W=radius * 2.0
   def f64 H=W
   def f64 hw=thickness * 0.5
   def f64 halfLen=0.2 * W
   def f64 centerR=0.125 * W
   def int c=sp.fade(color, 1.0)
   def f64 time=phase
   def f64 p=sp.mod(time, 1.0)
   def list kt=[0.0, 0.1, 0.33, 0.66, 0.8, 1.0]
   def list sv=[0.0, 0.0, 1.0, 1.0, 0.0, 0.0]
   def list dv=[- 0.9, - 0.9, 0.0, 0.9, 0.9, 0.9]
   def f64 s=_kf(kt, sv, 6, p)
   def f64 dy=_kf(kt, dv, 6, p) * H
   mut f64 rot=0.0
   if mode == 1 {
      rot = sp.mod(time / 4.0, 1.0) * 2.0 * PI
   } else {
      rot = float((int((sp.mod(time / 4.0, 1.0) * 4.0)))) * (PI * 0.5)
   }
   if mode == 2 {
      rot = - rot
   }
   def f64 ca=cos(rot)
   def f64 sa=sin(rot)
   _dot(ctx, _pt(0.0 - dy * sa, 0.0 + dy * ca), centerR, c, num_segments)
   def f64 bxo=0.2 * W + s * (0.7 * W)
   for i in range(2) {
      def f64 ox=(i == 0) ? - bxo : bxo
      _rrect(ctx, 0.0 + ox * ca, 0.0 + ox * sa, halfLen, hw, ca, sa, c)
   }
}

fn render(str name,dict c,dict o) bool {
   if name=="SpinnerFadeBars" { _fade_bars(c,o) return true }
   if name=="SpinnerBarsRotateFade" { _rotate_fade(c,o) return true }
   if name=="SpinnerBarsScaleMiddle" { _scale_middle(c,o) return true }
   if name=="SpinnerBarChartSine" { _chart_sine(c,o) return true }
   if name=="SpinnerBarChartAdvSine" { _chart_adv_sine(c,o) return true }
   if name=="SpinnerBarChartAdvSineFade" { _chart_adv_sine_fade(c,o) return true }
   if name=="SpinnerBarChartRainbow" { _chart_rainbow(c,o) return true }
   if name=="SpinnerFluid" { _fluid(c,o) return true }
   if name=="SpinnerFluidPoints" { _fluid_points(c,o) return true }
   if name=="SpinnerBarsSeqPulse" { _bars_seq_pulse(c,o) return true }
   if name=="SpinnerBarsCascadeGrow" { _bars_cascade_grow(c,o) return true }
   if name=="SpinnerBarsRise" { _bars_rise(c,o) return true }
   if name=="SpinnerBarsCornerHop" { _bars_corner_hop(c,o) return true }
   if name=="SpinnerBarsDiagonalGrow" { _bars_diagonal_grow(c,o) return true }
   if name=="SpinnerBarsBounceCenter" { _bars_bounce_center(c,o) return true }
   if name=="SpinnerBarsScaleAlt" { _bars_scale_alt(c,o) return true }
   if name=="SpinnerBarsCornerWave" { _bars_corner_wave(c,o) return true }
   if name=="SpinnerBarsJump" { _bars_jump(c,o) return true }
   if name=="SpinnerBarsDoubleRow" { _bars_double_row(c,o) return true }
   if name=="SpinnerBarsSixPulse" { _bars_six_pulse(c,o) return true }
   if name=="SpinnerBarsSixStagger" { _bars_six_stagger(c,o) return true }
   if name=="SpinnerBarsMorphPlus" { _bars_morph_plus(c,o) return true }
   if name=="SpinnerBarsFlipSix" { _bars_flip_six(c,o) return true }
   if name=="SpinnerBarsSwapTriBottom" { _bars_swap_tri_bottom(c,o) return true }
   if name=="SpinnerBarsSwapTriZigzag" { _bars_swap_tri_zigzag(c,o) return true }
   if name=="SpinnerBarsMorphDiagonal" { _bars_morph_diagonal(c,o) return true }
   if name=="SpinnerBarsSlideDiagonal" { _bars_slide_diagonal(c,o) return true }
   if name=="SpinnerBarsConicAlternate" { _bars_conic_alternate(c,o) return true }
   if name=="SpinnerBarsConicWalk" { _bars_conic_walk(c,o) return true }
   if name=="SpinnerBarsMarchIn" { _bars_march_in(c,o) return true }
   if name=="SpinnerBarsMarchDown" { _bars_march_down(c,o) return true }
   if name=="SpinnerBarsWaveSkew" { _bars_wave_skew(c,o) return true }
   if name=="SpinnerBarsRowDrop" { _bars_row_drop(c,o) return true }
   if name=="SpinnerBarsZigzagRows" { _bars_zigzag_rows(c,o) return true }
   if name=="SpinnerBarsFillCascade" { _bars_fill_cascade(c,o) return true }
   if name=="SpinnerBarsPingPongRows" { _bars_ping_pong_rows(c,o) return true }
   if name=="SpinnerBarsWaveRowsWide" { _bars_wave_rows_wide(c,o) return true }
   if name=="SpinnerBarsGridFade" { _bars_grid_fade(c,o) return true }
   if name=="SpinnerBarsGridSpread" { _bars_grid_spread(c,o) return true }
   if name=="SpinnerBarsStretch" { _bars_stretch(c,o) return true }
   if name=="SpinnerBarsStretchSeq" { _bars_stretch_seq(c,o) return true }
   if name=="SpinnerBarsBounceBall" { _bars_bounce_ball(c,o) return true }
   if name=="SpinnerBarsKnockDots" { _bars_knock_dots(c,o) return true }
   if name=="SpinnerBarsStaircase" { _bars_staircase(c,o) return true }
   if name=="SpinnerBarsKnockAway" { _bars_knock_away(c,o) return true }
   if name=="SpinnerBarsGates" { _bars_gates(c,o) return true }
   if name=="SpinnerBarsCapture" { _bars_capture(c,o) return true }
   if name=="SpinnerBarsEscape" { _bars_escape(c,o) return true }
   if name=="SpinnerBarsDevour" { _bars_devour(c,o) return true }
   if name=="SpinnerBarsLift" { _bars_lift(c,o) return true }
   if name=="SpinnerBarsGapSlide" { _bars_gap_slide(c,o) return true }
   if name=="SpinnerBarsConverge" { _bars_converge(c,o) return true }
   if name=="SpinnerBarsSwapEnds" { _bars_swap_ends(c,o) return true }
   if name=="SpinnerBarsRelay" { _bars_relay(c,o) return true }
   if name=="SpinnerBarsPush" { _bars_push(c,o) return true }
   if name=="SpinnerBarsPushWave" { _bars_push_wave(c,o) return true }
   if name=="SpinnerBarsGather" { _bars_gather(c,o) return true }
   if name=="SpinnerBarsSplit" { _bars_split(c,o) return true }
   if name=="SpinnerBarsSlot" { _bars_slot(c,o) return true }
   false
}
