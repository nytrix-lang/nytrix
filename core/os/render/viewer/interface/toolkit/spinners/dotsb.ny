;; Native port of ImSpinner (MIT), imspinner_dots.h, definitions 32..64.
;; Upstream revision: 8a4e32433f4bfde358db761aec345823c342121c (Dalerank).
;; Positions are relative to the spinner centre, with positive y downward.
module core.os.render.viewer.interface.toolkit.spinners.dotsb(render)
use core
use core.math (sin,cos,abs,min,max,PI)
use core.os.render.viewer.interface.toolkit.spinners.paint as sp

fn _speed(str name) f64 {
   if name=="SpinnerDotsCircle" { return 0.66 }
   if name=="SpinnerDotsTwin" || name=="SpinnerDotsCollapse" || name=="SpinnerDotsTrack" { return 0.5 }
   if name=="SpinnerDotsHop" { return 1.0/1.5 }
   if name=="SpinnerDotsWiper" || name=="SpinnerDotsCorners" { return 2.0 }
   1.0
}

;; Piecewise-linear tracks: each keyframe is [phase,x,y].
fn _sample(list k,f64 t) list {
   mut int seg=0
   for i in range(k.len-1) {
      if t>=float(k[i][0]) { seg=i }
   }
   def list a=k[seg],b=k[seg+1]
   def f64 dt=float(b[0])-float(a[0])
   def f64 u=dt>0.0 ? (t-float(a[0]))/dt : 0.0
   [sp.lerp(float(a[1]),float(b[1]),u),sp.lerp(float(a[2]),float(b[2]),u)]
}

fn _sample_x(list k,f64 t) f64 {
   def list p=_sample(k,t)
   float(p[0])
}

fn _draw_tracks(dict c,list tracks,f64 t,f64 sx,f64 sy,f64 th,int ink) {
   for track in tracks {
      def list p=_sample(track,t)
      sp.dot(c,float(p[0])*sx,float(p[1])*sy,th,ink)
   }
}

;; Uniformly spaced keyframes: each path contains [x,y] pairs.
fn _draw_uniform(dict c,list tracks,int seg,int nxt,f64 u,f64 sx,f64 sy,f64 th,int ink) {
   for track in tracks {
      def list a=track[seg],b=track[nxt]
      sp.dot(c,sp.lerp(float(a[0]),float(b[0]),u)*sx,sp.lerp(float(a[1]),float(b[1]),u)*sy,th,ink)
   }
}

;; Upstream tile overlays omit coincident centres within half a dot radius.
;; Rolling and Twin also reject centres outside their permitted row area.
fn _add_point(list pts,f64 x,f64 y,f64 th,int cap) list {
   for p in pts {
      def f64 dx=float(p[0])-x,dy=float(p[1])-y
      if dx*dx+dy*dy<th*th*0.25 { return pts }
   }
   if pts.len>=cap { return pts }
   pts.append([x,y])
}

fn _add_row_point(list pts,f64 x,f64 y,f64 radius,f64 th,int cap) list {
   if abs(x)>radius+th || abs(y)>radius { return pts }
   _add_point(pts,x,y,th,cap)
}

fn _draw_points(dict c,list pts,f64 th,int ink) {
   for p in pts { sp.dot(c,float(p[0]),float(p[1]),th,ink) }
}

fn _circle(dict c,f64 th,int ink,f64 t) {
   def f64 tx=t<0.5 ? t*2.0 : 2.0-t*2.0
   def f64 a=-2.0*PI*t
   sp.dot(c,3.47*th*tx,0.0,th,ink)
   sp.dot(c,3.47*th*(tx-1.0),0.0,th,ink)
   sp.dot(c,3.47*th*cos(a),3.47*th*sin(a),th,ink)
}

fn _square(dict c,f64 radius,f64 th,int ink,f64 t) {
   def f64 r=float(max(radius-th,th))
   def list tl=[-r,-r],tr=[r,-r],bl=[-r,r],br=[r,r]
   def int seg=int(min(3,int(t*4.0)))
   _draw_uniform(c,[[tl,tr,tr,tr,br],[bl,bl,tl,tl,tl],[br,br,br,bl,bl]],seg,seg+1,t*4.0-float(seg),1.0,1.0,th,ink)
}

fn _shuffle(dict c,f64 th,int ink,f64 t) {
   def list tracks=[
      [[-3.0,0.0],[-3.0,-1.0],[0.0,-1.0],[0.0,0.0]],
      [[0.0,0.0],[0.0,1.0],[-3.0,1.0],[-3.0,0.0]],
      [[0.0,0.0],[0.0,1.0],[3.0,1.0],[3.0,0.0]],
      [[3.0,0.0],[3.0,-1.0],[0.0,-1.0],[0.0,0.0]]
   ]
   def int seg=int(min(2,int(t*3.0)))
   _draw_uniform(c,tracks,seg,seg+1,t*3.0-float(seg),th,th,th,ink)
}

fn _split(dict c,f64 radius,f64 th,int ink,f64 t) {
   def list upper=[
      [-0.25,-1.0,-1.0,-1.0,-0.25,-0.25],
      [-0.25,-0.50,-1.0,-1.0,-1.0,-0.25],
      [-0.25,-0.25,-0.25,-1.0,-1.0,-1.0]
   ]
   def list lower=[
      [0.25,1.0,1.0,1.0,0.25,0.25],
      [0.25,0.25,1.0,1.0,1.0,0.25],
      [0.25,0.25,0.25,1.0,1.0,1.0]
   ]
   def int seg=int(min(5,int(t*6.0))),nxt=(seg+1)%6
   def f64 u=t*6.0-float(seg)
   for col in range(3) {
      def f64 x=(float(col)-1.0)*radius*0.7
      def f64 yu=sp.lerp(float(upper[col][seg]),float(upper[col][nxt]),u)*radius*0.6
      def f64 yl=sp.lerp(float(lower[col][seg]),float(lower[col][nxt]),u)*radius*0.6
      sp.dot(c,x,yu,th,ink)
      sp.dot(c,x,yl,th,ink)
   }
}

fn _leader(dict c,f64 radius,f64 th,int ink,f64 t) {
   def list xs=[[-1.0,-1.0,1.0,1.0],[0.0,0.0,-1.0,-1.0],[0.0,0.0,-1.0,-1.0],[1.0,1.0,0.0,0.0],[1.0,1.0,0.0,0.0]]
   def list ys=[[0.0,0.0,0.0,0.0],[-0.25,-1.0,-1.0,-0.25],[0.25,1.0,1.0,0.25],[-0.25,-1.0,-1.0,-0.25],[0.25,1.0,1.0,0.25]]
   def int seg=t<0.75 ? int(t/0.25) : 3
   def int nxt=t<0.75 ? seg+1 : 3
   def f64 u=t<0.75 ? (t-float(seg)*0.25)/0.25 : 0.0
   for i in range(5) {
      def f64 x=sp.lerp(float(xs[i][seg]),float(xs[i][nxt]),u)*radius*0.7
      def f64 y=sp.lerp(float(ys[i][seg]),float(ys[i][nxt]),u)*radius*0.6
      sp.dot(c,x,y,th,ink)
   }
}

fn _rolling(dict c,f64 radius,f64 th,int ink,f64 phase,f64 t) {
   def f64 w=radius*2.0,tw=w*0.75
   def f64 t1=sp.mod(phase*2.0,1.0)
   def f64 flip=t<0.5 ? 1.0 : -1.0
   def f64 rot=(t1<=0.8 ? t1/0.8 : 1.0)*2.0*PI
   def f64 tx=-0.375*w
   def f64 cs=cos(rot),sn=sin(rot)
   mut list pts=[]
   for i in range(7) {
      def f64 n=float(i)-3.0
      def f64 lx=-radius+n*tw+tw/6.0
      pts=_add_row_point(pts,lx*flip,0.0,radius,th,8)
   }
   for i in range(7) {
      def f64 n=float(i)-3.0
      def f64 lx=-radius+n*tw+tw/6.0
      if lx>=0.0 { pts=_add_row_point(pts,lx*cs+tx,lx*sn,radius,th,8) }
   }
   _draw_points(c,pts,th,ink)
}

fn _triangle(dict c,f64 radius,f64 th,int ink,f64 t) {
   def f64 hy=radius/1.154
   def f64 u=t<0.5 ? t*2.0 : 1.0
   def list top=[0.0,-hy],bl=[-radius,hy],br=[radius,hy]
   _draw_uniform(c,[[top,br],[bl,top],[br,bl]],0,1,u,1.0,1.0,th,ink)
}

fn _cascade(dict c,f64 radius,f64 th,int ink,f64 t) {
   def list tracks=[
      [[0.0,-1.0,-2.0],[0.1667,-1.0,0.0],[0.6667,-1.0,2.0],[1.0,-1.0,2.0]],
      [[0.0,0.0,-2.0],[0.3333,0.0,0.0],[0.8333,0.0,2.0],[1.0,0.0,2.0]],
      [[0.0,1.0,-2.0],[0.45,1.0,0.0],[0.8333,1.0,0.0],[1.0,1.0,2.0]]
   ]
   _draw_tracks(c,tracks,t,radius,radius,th,ink)
}

fn _swap(dict c,f64 th,int ink,f64 t) {
   def f64 d=20.0/7.5*th
   def list tracks=[
      [[0.0,-1.0,0.0],[0.25,-1.0,-1.0],[0.5,0.0,-1.0],[0.75,1.0,-1.0],[1.0,1.0,0.0]],
      [[0.0,1.0,0.0],[0.25,1.0,1.0],[0.5,0.0,1.0],[0.75,-1.0,1.0],[1.0,-1.0,0.0]]
   ]
   sp.dot(c,0.0,0.0,th,ink)
   _draw_tracks(c,tracks,t,d,d,th,ink)
}

fn _spread(dict c,f64 th,int ink,f64 t) {
   def f64 far=60.0/7.5,near=19.0/7.5
   def list tracks=[
      [[0.0,-far,0.0],[0.4,-near,0.0],[1.0,far,0.0]],
      [[0.0,-far,0.0],[0.3333,0.0,0.0],[0.8333,far,0.0],[1.0,far,0.0]],
      [[0.0,-far,0.0],[0.1667,near,0.0],[0.6667,far,0.0],[1.0,far,0.0]]
   ]
   sp.dot(c,0.0,0.0,th,ink)
   _draw_tracks(c,tracks,t,th,th,th,ink)
}

fn _twin(dict c,f64 radius,f64 th,int ink,f64 t) {
   def f64 pw=radius,tw=pw*0.75
   mut f64 txf=0.0,rot=2.0*PI
   if t<=0.25 {
      txf=-0.25*(t/0.25)
      rot=0.0
   } elif t<=0.5 {
      txf=-0.25
      rot=(t-0.25)/0.25*2.0*PI
   } elif t<=0.75 {
      txf=-0.25*(1.0-(t-0.5)/0.25)
   }
   def f64 tx=txf*pw,cs=cos(rot),sn=sin(rot)
   mut list pts=[]
   for h in range(2) {
      def f64 s=h==0 ? 1.0 : -1.0
      def f64 ox=h==0 ? -pw*0.5 : pw*0.5
      for i in range(6) {
         def f64 n=float(i)-2.0
         def f64 px=n*tw+tw/3.0-pw*0.5
         def f64 rx=px*cs+tx,ry=px*sn
         pts=_add_row_point(pts,ox+s*rx,s*ry,radius,th,16)
      }
   }
   _draw_points(c,pts,th,ink)
}

fn _hop(dict c,f64 radius,f64 th,int ink,f64 phase,f64 t) {
   def list d1=[[0.0,0.0,-1.0],[0.31,0.0,-1.0],[0.33,0.0,1.0],[0.43,0.0,-1.0],[1.0,0.0,-1.0]]
   def list d2=[[0.0,1.0,-1.0],[0.64,1.0,-1.0],[0.66,1.0,1.0],[0.79,1.0,-1.0],[1.0,1.0,-1.0]]
   def f64 hy=radius*28.0/50.0
   def f64 gx=t<=0.79 ? 0.0 : -(t-0.79)/0.21*radius*2.0/3.0
   def f64 xr=radius*(-0.76+2.28*t)
   def f64 tb=sp.mod(phase*3.0,1.0)
   def f64 hop=sin(tb*PI)*hy*0.12
   for track in [d1,d2] {
      def list p=_sample(track,t)
      sp.dot(c,float(p[0])*radius+gx,float(p[1])*hy,th,ink)
   }
   sp.dot(c,xr+gx,-hy-hop,th,ink)
}

fn _jiggle(dict c,f64 radius,f64 th,int ink,f64 t) {
   def list d1=[[0.0,-0.5,0.0],[0.24,-0.5,0.0],[0.89,-0.5,0.0],[0.90,-0.7,0.0],[1.0,-0.5,0.0]]
   def list d2=[[0.0,0.5,0.0],[0.40,0.7,0.0],[0.50,0.5,0.0],[1.0,0.5,0.0]]
   def f64 ty=-radius*6.0/44.0
   def f64 end_x=radius*0.1/44.0
   def f64 shake=end_x*t+radius*0.06*sin(t*PI*10.0)*(1.0-t)
   sp.dot(c,_sample_x(d1,t)*radius,ty,th,ink)
   sp.dot(c,_sample_x(d2,t)*radius,ty,th,ink)
   sp.dot(c,shake,ty,th,ink)
}

fn _vibrate(dict c,f64 radius,f64 th,int ink,f64 phase,f64 t) {
   def f64 ty=-radius*6.0/25.0
   def f64 lx=-radius*19.0/25.0,rx=radius*19.0/25.0
   def f64 tv=sp.mod(phase*2.0,1.0)
   def f64 end_x=radius*0.12/25.0,end_y=-radius*0.15/25.0
   def f64 shake_x=end_x*t+radius*0.06*sin(t*PI*10.0)*(1.0-t)
   def f64 shake_y=end_y*tv+radius*0.05*sin(tv*PI*10.0)*(1.0-tv)
   sp.dot(c,lx,ty,th,ink)
   sp.dot(c,rx,ty,th,ink)
   sp.dot(c,shake_x,ty+shake_y,th,ink)
}

fn _wiper(dict c,f64 radius,f64 th,int ink,f64 phase) {
   def f64 rc=radius*0.25,sx=radius*0.75
   def f64 p=sp.mod(phase,2.0)
   def f64 u=p<1.0 ? p : 2.0-p
   def f64 rot=u<=0.4 ? 0.0 : (u-0.4)/0.6*PI*0.5
   def f64 cs=cos(rot),sn=sin(rot)
   sp.dot(c,-sx,0.0,th,ink)
   sp.dot(c,sx,0.0,th,ink)
   sp.dot(c,-rc+rc*cs,-rc*sn,th,ink)
   sp.dot(c,rc-rc*cs,rc*sn,th,ink)
}

fn _collapse(dict c,f64 th,int ink,f64 t) {
   def f64 u=th/6.0
   def list spread=[[0.0,0.0,0.0],[0.2,4.0,0.0],[0.4,8.0,0.0],[0.6,12.0,0.0],[0.8,16.0,0.0],[0.9,0.0,0.0],[1.0,0.0,0.0]]
   def list rx=[[0.0,40.0,0.0],[0.1,12.0,0.0],[0.2,0.0,0.0],[0.9,40.0,0.0],[1.0,40.0,0.0]]
   def list lx=[[0.0,-40.0,0.0],[0.3,-12.0,0.0],[0.4,0.0,0.0],[0.9,-40.0,0.0],[1.0,-40.0,0.0]]
   def list by=[[0.0,40.0,0.0],[0.5,12.0,0.0],[0.6,0.0,0.0],[0.9,40.0,0.0],[1.0,40.0,0.0]]
   def list ty=[[0.0,-40.0,0.0],[0.7,-12.0,0.0],[0.8,0.0,0.0],[0.9,-40.0,0.0],[1.0,-40.0,0.0]]
   sp.dot(c,0.0,0.0,th+_sample_x(spread,t)*u,ink)
   sp.dot(c,_sample_x(rx,t)*u,0.0,th,ink)
   sp.dot(c,_sample_x(lx,t)*u,0.0,th,ink)
   sp.dot(c,0.0,_sample_x(by,t)*u,th,ink)
   sp.dot(c,0.0,_sample_x(ty,t)*u,th,ink)
}

fn _flip(dict c,f64 th,int ink,f64 t) {
   def f64 s=th*2.0
   def f64 col=s*0.665,sep=s*1.33,py=s*0.665
   def f64 gy=t*(s-2.33*s)
   def f64 a=PI*t,pyw=py+gy
   sp.dot(c,-col,pyw,th,ink)
   sp.dot(c,-col-sep*sin(a),pyw-sep*cos(a),th,ink)
   sp.dot(c,col,pyw,th,ink)
   sp.dot(c,col+sep*sin(a),pyw-sep*cos(a),th,ink)
}

fn _turn(dict c,f64 th,int ink,f64 t) {
   def f64 s=th*2.0
   def f64 col=s*0.665,sep=s*1.33,py=s*0.665
   def f64 a=t<=0.7 ? 0.0 : (t-0.7)/0.3*(-PI*1.5)
   sp.dot(c,-col,py,th,ink)
   sp.dot(c,-col+sep*sin(a),py-sep*cos(a),th,ink)
   sp.dot(c,col,-py,th,ink)
   sp.dot(c,col+sep*sin(a),-py+sep*cos(a),th,ink)
}

fn _carousel(dict c,f64 radius,f64 th,int ink,f64 t) {
   def f64 w=radius*2.0,tx=0.375*w
   def f64 rot=PI*t,cs=cos(rot),sn=sin(rot)
   def f64 loader_tx=tx*t
   def f64 lx=-0.75*radius,rx=0.75*radius
   mut list pts=[]
   pts=_add_point(pts,lx+loader_tx,0.0,th,4)
   pts=_add_point(pts,rx+loader_tx,0.0,th,4)
   for x in [lx,rx] {
      ;; Rotate, translate, rotate back, then apply the loader translation.
      def f64 x1=float(x)*cs,y1=float(x)*sn
      def f64 x2=x1+tx,y2=y1
      pts=_add_point(pts,x2*cs+y2*sn+loader_tx,-x2*sn+y2*cs,th,4)
   }
   _draw_points(c,pts,th,ink)
}

fn _half_turn(dict c,f64 radius,f64 th,int ink,f64 t) {
   def f64 a_fwd=t<=0.8 ? 0.0 : (t-0.8)/0.2*PI
   def f64 a_rev=t<=0.8 ? PI : PI-(t-0.8)/0.2*PI
   def f64 cs_f=cos(a_fwd),sn_f=sin(a_fwd),cs_r=cos(a_rev),sn_r=sin(a_rev)
   def list x_lr=[-0.8*radius,0.8*radius],x_mid=[-radius/3.0,radius/3.0]
   for i in range(2) {
      def f64 x=float(x_lr[i]),m=float(x_mid[i])
      sp.dot(c,x*cs_f,x*sn_f,th,ink)
      sp.dot(c,m*cs_r,m*sn_r,th,ink)
   }
}

fn _slide_flip(dict c,f64 radius,f64 th,int ink,f64 t) {
   def f64 w=radius*2.0,wp=w*(140.0/300.0)
   def f64 ox_b=wp*(3.0/14.0),ox_a=wp*(11.0/14.0)
   def f64 tx=wp*(4.0/7.0)*t
   def f64 ang=PI*t,cs=cos(ang),sn=sin(ang)
   def f64 base_b=-radius,base_a=radius-wp
   for x in [ox_b,ox_a] {
      def f64 dx=float(x)-ox_b
      sp.dot(c,base_b+ox_b+dx*cs+tx,dx*sn,th,ink)
   }
   for x in [ox_b,ox_a] {
      def f64 dx=float(x)-ox_a
      sp.dot(c,base_a+ox_a+dx*cs-tx,-dx*sn,th,ink)
   }
}

fn _half_angle(f64 phase) f64 {
   def f64 u=sp.mod(phase,1.0)
   u<0.5 ? u*2.0*PI : PI
}

fn _stagger_turn(dict c,f64 radius,f64 th,int ink,f64 phase) {
   def f64 td=0.375*radius*2.0
   def f64 ang_b=_half_angle(phase),ang_a=_half_angle(phase+0.5)
   def f64 cs_b=cos(ang_b),sn_b=sin(ang_b),cs_a=cos(ang_a),sn_a=sin(ang_a)
   mut list pts=[]
   for x in [-0.75*radius,0.75*radius] {
      def f64 lx=float(x)
      pts=_add_point(pts,lx*cs_b,lx*sn_b,th,4)
      pts=_add_point(pts,lx*cs_a+td,lx*sn_a,th,4)
   }
   _draw_points(c,pts,th,ink)
}

;; Stretch and MirrorStretch share the aspect-ratio keyframes. The latter
;; also translates the layers in x and flips y on alternate cycles.
fn _stretch(dict c,f64 radius,f64 th,int ink,f64 phase,f64 t,bool mirrored) {
   def f64 hc=radius*2.0/5.0
   def f64 ty_max=(8.0/15.0)*hc
   def f64 tx_max=mirrored ? (19.0/15.0)*hc : 0.0
   def f64 flip_y=mirrored && sp.mod(phase,2.0)>=1.0 ? -1.0 : 1.0
   mut f64 tx=0.0,ty=0.0,ar=2.3
   if t<=0.33 {
      ty=ty_max*(t/0.33)
   } elif t<=0.66 {
      def f64 u=(t-0.33)/0.33
      tx=tx_max*u
      ty=ty_max
      ar=2.3+(3.7-2.3)*u
   } else {
      tx=tx_max
      ty=ty_max*(1.0-(t-0.66)/0.34)
      ar=3.7
   }
   def f64 pw=hc*ar,half=hc*0.5
   sp.dot(c,-radius+half+tx,flip_y*ty,th,ink)
   sp.dot(c,-radius+pw-half+tx,flip_y*ty,th,ink)
   sp.dot(c,radius-pw+half-tx,-flip_y*ty,th,ink)
   sp.dot(c,radius-half-tx,-flip_y*ty,th,ink)
}

fn _pinch(dict c,f64 th,int ink,f64 phase) {
   def f64 u=th/3.0
   def f64 p1=sp.mod(phase/0.75,2.0)
   def f64 u1=p1<=1.0 ? p1 : 2.0-p1
   def f64 pinch=u1<=0.2 ? 0.0 : u1<=0.6 ? (u1-0.2)/0.4 : 1.0
   def f64 p2=sp.mod(phase/1.5,1.0)
   def f64 ang=p2<=0.25 ? 0.0 : p2<=0.5 ? (p2-0.25)/0.25*PI : PI
   def f64 cs=cos(ang),sn=sin(ang)
   def list ax=[-30.0*u,-10.0*u,10.0*u,30.0*u]
   def list bx=[-14.0*u,-12.0*u,12.0*u,14.0*u]
   def list br=[th*3.0,th*2.0,th*2.0,th*3.0]
   sp.dot(c,0.0,0.0,th,ink)
   for i in range(4) {
      def f64 x=sp.lerp(float(ax[i]),float(bx[i]),pinch)
      def f64 r=sp.lerp(th*2.0,float(br[i]),pinch)
      sp.dot(c,x*cs,x*sn,r,ink)
   }
}

fn _corners(dict c,f64 radius,f64 th,int ink,f64 t) {
   def f64 r=radius*0.6
   def list p0=[-r,-r],p1=[r,-r],p2=[r,r],p3=[-r,r]
   _draw_uniform(c,[[p0,p1],[p1,p2],[p2,p3],[p3,p0]],0,1,t,1.0,1.0,th,ink)
}

fn _nudge_rotate(dict c,f64 radius,f64 th,int ink,f64 t) {
   def f64 w=radius*2.0,wp=w*(140.0/300.0)
   def f64 dot_l=wp*(3.0/14.0),dot_r=wp*(11.0/14.0),nudge=wp*(4.0/14.0)
   def f64 nk=t<0.3 ? t/0.3 : t<=0.7 ? 1.0 : (1.0-t)/0.3
   def f64 ang=t<=0.3 ? 0.0 : t<=0.5 ? (t-0.3)/0.2*PI : PI
   def f64 cs=cos(ang),sn=sin(ang)
   def f64 tx_b=nudge*nk,tx_a=-nudge*nk
   def list xs=[-radius+dot_l+tx_b,-radius+dot_r+tx_b,radius-wp+dot_l+tx_a,radius-wp+dot_r+tx_a]
   for x in xs {
      sp.dot(c,float(x)*cs,float(x)*sn,th,ink)
   }
}

fn _unfold_slot(int i,f64 u) f64 {
   if i==0 || u<=0.1 { return 0.0 }
   if u<=0.33 { return (u-0.1)/0.23 }
   if i==1 { return 1.0 }
   if u<=0.66 { return 1.0+(u-0.33)/0.33 }
   if i==2 { return 2.0 }
   if u<=0.9 { return 2.0+(u-0.66)/0.24 }
   3.0
}

fn _unfold(dict c,f64 radius,f64 th,int ink,f64 phase) {
   def f64 p1=sp.mod(phase/0.75,2.0)
   def f64 u1=p1<=1.0 ? p1 : 2.0-p1
   def f64 p2=sp.mod(phase/1.5,2.0)
   def f64 u2=p2<=1.0 ? p2 : 2.0-p2
   def f64 flip=u2<0.5 ? 1.0 : -1.0
   def list slots=[-0.8,-1.0/3.0,1.0/3.0,0.8]
   for d in range(4) {
      def f64 s=_unfold_slot(d,u1)
      def int i0=int(s),i1=int(min(i0+1,3))
      def f64 f=s-float(i0)
      def f64 x=flip*radius*sp.lerp(float(slots[i0]),float(slots[i1]),f)
      sp.dot(c,x,0.0,th,ink)
   }
}

;; SpreadShuttle shortens the cross-row motion and spreads the middle pair
;; during the final 40 percent of the cycle.
fn _shuttle(dict c,f64 radius,f64 th,int ink,f64 t,bool spread_middle) {
   def f64 w=radius*2.0,hc=w/5.0,r=hc*0.5
   def f64 bx_l=-radius+r,bx_r=radius-r
   def f64 tx_max=(spread_middle ? 4.0/3.0 : 4.0)*hc
   mut f64 tx=0.0,ty=0.0
   if t<=0.33 {
      ty=1.3*hc*(t/0.33)
   } elif t<=0.66 {
      tx=tx_max*((t-0.33)/0.33)
      ty=1.3*hc
   } else {
      tx=tx_max
      ty=1.3*hc*(1.0-(t-0.66)/0.34)
   }
   def f64 spread=spread_middle && t>0.6 ? (t-0.6)/0.4 : 0.0
   def f64 mid_l=sp.lerp(-radius+w/3.0,-0.8*radius,spread)
   def f64 mid_r=sp.lerp(-radius+2.0*w/3.0,0.8*radius,spread)
   sp.dot(c,mid_l,0.0,th,ink)
   sp.dot(c,mid_r,0.0,th,ink)
   sp.dot(c,bx_l+tx,ty,th,ink)
   sp.dot(c,bx_r-tx,ty,th,ink)
}

fn _triad(dict c,f64 radius,f64 th,int ink,f64 t) {
   def f64 third=1.0/3.0
   def list tracks=[
      [[0.0,-1.0,0.0],[0.33,-1.0,0.0],[0.66,-third,0.0],[1.0,-third,0.0]],
      [[0.0,-third,0.1],[0.33,-third,0.4],[0.66,-1.0,0.4],[1.0,-1.0,0.1]],
      [[0.0,-third,-0.1],[0.33,-third,-0.4],[0.66,-1.0,-0.4],[1.0,-1.0,-0.1]],
      [[0.0,1.0,0.0],[0.33,1.0,0.0],[0.66,third,0.0],[1.0,third,0.0]],
      [[0.0,third,0.1],[0.33,third,0.4],[0.66,1.0,0.4],[1.0,1.0,0.1]],
      [[0.0,third,-0.1],[0.33,third,-0.4],[0.66,1.0,-0.4],[1.0,1.0,-0.1]]
   ]
   for i in range(6) {
      def list p=_sample(tracks[i],t)
      def f64 r=i==0 || i==3 ? th*1.25 : th
      sp.dot(c,float(p[0])*radius,float(p[1])*radius,r,ink)
   }
}

fn _sat_spin(f64 t) f64 {
   t<=0.58 ? 0.0 : (t-0.58)/0.42*PI*2.0
}

fn _satellite(dict c,f64 radius,f64 th,int ink,f64 phase,f64 t) {
   def f64 orbit=0.75*radius
   def f64 ang_b=_sat_spin(t),ang_a=-_sat_spin(sp.mod(phase+0.5,1.0))
   sp.dot(c,-orbit,0.0,th,ink)
   sp.dot(c,orbit,0.0,th,ink)
   sp.dot(c,-orbit+orbit*cos(ang_b),orbit*sin(ang_b),th,ink)
   sp.dot(c,orbit-orbit*cos(ang_a),-orbit*sin(ang_a),th,ink)
}

fn _track(dict c,f64 radius,f64 th,int ink,f64 t) {
   ;; Third column stores the angle in degrees rather than y.
   def list k=[[0.0,0.375,0.0],[0.1667,0.375,90.0],[0.3333,-0.375,90.0],
      [0.5,-0.375,180.0],[0.6667,-0.375,270.0],[0.8333,0.375,270.0],[1.0,0.375,360.0]]
   def list p=_sample(k,t)
   def f64 tdx=float(p[0])*radius*2.0,ang=float(p[1])*PI/180.0
   def f64 cs=cos(ang),sn=sin(ang),edge=0.75*radius
   sp.dot(c,-edge,0.0,th,ink)
   sp.dot(c,edge,0.0,th,ink)
   sp.dot(c,-edge*cs+tdx,-edge*sn,th,ink)
   sp.dot(c,edge*cs+tdx,edge*sn,th,ink)
}

fn render(str name,dict c,dict o) bool {
   def f64 radius=float(c["radius"])
   def f64 th=sp.num(o,"thickness",2.0)
   def int ink=int(c["color"])
   def f64 phase=float(c["time"])*sp.num(o,"speed",_speed(name))
   def f64 t=sp.mod(phase,1.0)
   if name=="SpinnerDotsCircle" { _circle(c,th,ink,t) }
   elif name=="SpinnerDotsSquare" { _square(c,radius,th,ink,t) }
   elif name=="SpinnerDotsShuffle" { _shuffle(c,th,ink,t) }
   elif name=="SpinnerDotsSplit" { _split(c,radius,th,ink,t) }
   elif name=="SpinnerDotsLeader" { _leader(c,radius,th,ink,t) }
   elif name=="SpinnerDotsRolling" { _rolling(c,radius,th,ink,phase,t) }
   elif name=="SpinnerDotsTriangle" { _triangle(c,radius,th,ink,t) }
   elif name=="SpinnerDotsCascade" { _cascade(c,radius,th,ink,t) }
   elif name=="SpinnerDotsSwap" { _swap(c,th,ink,t) }
   elif name=="SpinnerDotsSpread" { _spread(c,th,ink,t) }
   elif name=="SpinnerDotsTwin" { _twin(c,radius,th,ink,t) }
   elif name=="SpinnerDotsHop" { _hop(c,radius,th,ink,phase,t) }
   elif name=="SpinnerDotsJiggle" { _jiggle(c,radius,th,ink,t) }
   elif name=="SpinnerDotsVibrate" { _vibrate(c,radius,th,ink,phase,t) }
   elif name=="SpinnerDotsWiper" { _wiper(c,radius,th,ink,phase) }
   elif name=="SpinnerDotsCollapse" { _collapse(c,th,ink,t) }
   elif name=="SpinnerDotsFlip" { _flip(c,th,ink,t) }
   elif name=="SpinnerDotsTurn" { _turn(c,th,ink,t) }
   elif name=="SpinnerDotsCarousel" { _carousel(c,radius,th,ink,t) }
   elif name=="SpinnerDotsHalfTurn" { _half_turn(c,radius,th,ink,t) }
   elif name=="SpinnerDotsSlideFlip" { _slide_flip(c,radius,th,ink,t) }
   elif name=="SpinnerDotsStaggerTurn" { _stagger_turn(c,radius,th,ink,phase) }
   elif name=="SpinnerDotsStretch" { _stretch(c,radius,th,ink,phase,t,false) }
   elif name=="SpinnerDotsMirrorStretch" { _stretch(c,radius,th,ink,phase,t,true) }
   elif name=="SpinnerDotsPinch" { _pinch(c,th,ink,phase) }
   elif name=="SpinnerDotsCorners" { _corners(c,radius,th,ink,t) }
   elif name=="SpinnerDotsNudgeRotate" { _nudge_rotate(c,radius,th,ink,t) }
   elif name=="SpinnerDotsUnfold" { _unfold(c,radius,th,ink,phase) }
   elif name=="SpinnerDotsShuttle" { _shuttle(c,radius,th,ink,t,false) }
   elif name=="SpinnerDotsSpreadShuttle" { _shuttle(c,radius,th,ink,t,true) }
   elif name=="SpinnerDotsTriad" { _triad(c,radius,th,ink,t) }
   elif name=="SpinnerDotsSatellite" { _satellite(c,radius,th,ink,phase,t) }
   elif name=="SpinnerDotsTrack" { _track(c,radius,th,ink,t) }
   else { return false }
   true
}
