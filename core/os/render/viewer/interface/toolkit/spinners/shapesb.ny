;; Native port of ImSpinner imspinner_shapes.h, latter half (17..33,
;; zero-based), excluding the three definitions in featuredshapes.ny.
;; Pinned revision 8a4e32433f4bfde358db761aec345823c342121c.
;; Copyright (c) 2021-2022 Dalerank, MIT; full license in spinner.ny.
;; Upstream CSS-port shapes have fixed palettes and ignore color/thickness.
;; Their time tables, transform origins and geometry are preserved here.
module core.os.render.viewer.interface.toolkit.spinners.shapesb(render)
use core
use core.math (sin,cos,sqrt,min,max,abs)
use core.os.render.viewer.interface.toolkit.spinners.paint as sp

def f64 PI=3.141592653589793
def int ORANGE=0xff00a5ff
def int PINK=0xff5533f0
def int PURPLE=0xff824b51
def int TEAL=0xff9bb025

fn _phase(f64 time,f64 period,int mode) f64 {
   def f64 t=sp.mod(time,period)/period
   if mode==2 { return 1.0-t }
   t
}

fn _pwl(list knots,list values,f64 t) f64 {
   if t<=float(knots[0]) { return float(values[0]) }
   for i in range(knots.len-1) {
      def f64 a=float(knots[i]),b=float(knots[i+1])
      if t<=b { return sp.lerp(float(values[i]),float(values[i+1]),(t-a)/(b-a)) }
   }
   float(values[values.len-1])
}

fn _ease(f64 u) f64 { def f64 k=1.0-u 1.0-k*k*k }

fn _pingpong(f64 t) f64 { 2.0*min(t,1.0-t) }

fn _deg(f64 a) f64 { a*PI/180.0 }

fn _corners(f64 x0,f64 y0,f64 x1,f64 y1) list {
   [[x0,y0],[x1,y0],[x1,y1],[x0,y1]]
}

;; The affine map is explicit: CSS transforms act right to left, then
;; the local reference-box coordinates become centered widget pixels.
@noinline
fn _map(list pts,f64 xx,f64 xy,f64 yx,f64 yy,f64 dx=0.0,f64 dy=0.0) list {
   mut list mapped=[]
   for p in pts {
      def f64 x=float(p[0]),y=float(p[1])
      mapped=mapped.append([xx*x+xy*y+dx,yx*x+yy*y+dy])
   }
   mapped
}

fn _rotate(list pts,f64 a,f64 px=0.0,f64 py=0.0) list {
   def f64 co=cos(a),si=sin(a)
   _map(pts,co,-si,si,co,px-px*co+py*si,py-px*si-py*co)
}

fn _shift(list pts,f64 dx,f64 dy) list { _map(pts,1.0,0.0,0.0,1.0,dx,dy) }

fn _scale(list pts,f64 sx,f64 sy,f64 px=0.0,f64 py=0.0) list {
   _map(pts,sx,0.0,0.0,sy,px*(1.0-sx),py*(1.0-sy))
}

@noinline
@effects(all)
fn _draw(dict c,list pts,f64 k,int ink) { sp.poly(c,_scale(pts,k,k),ink) }

fn _half_disc(f64 a0) list {
   mut list pts=[]
   for i in range(25) {
      def f64 a=_deg(a0+180.0*float(i)/24.0)
      pts=pts.append([20.0+20.0*cos(a),20.0+20.0*sin(a)])
   }
   pts
}

;; 18. SpinnerWalkBlocks: the two halves walk apart, drop and return
;; while the container translates and flips at the half-cycle.
@noinline
@effects(all)
fn _walk_blocks(dict c,f64 r,f64 t) {
   def f64 k=r/40.0
   def f64 cty=_pwl([0.0,0.3,0.5,0.7,1.0],[0.0,0.0,-10.0,-20.0,-20.0],t)
   def f64 csy=t<0.5 ? 1.0 : -1.0
   def list hK=[0.0,0.1,0.3,0.5,0.7,0.9,1.0]
   def f64 tx=_pwl(hK,[0.0,0.0,20.0,20.0,20.0,0.0,0.0],t)
   def f64 ty=_pwl(hK,[0.0,0.0,0.0,20.0,0.0,0.0,0.0],t)
   def f64 dy=cty-10.0*csy
   _draw(c,_map(_corners(0.0,0.0,40.0,20.0),1.0,0.0,0.0,csy,-20.0,dy),k,ORANGE)
   _draw(c,_map(_corners(0.0,-20.0,20.0,0.0),-1.0,0.0,0.0,csy,-tx,dy+csy*ty),k,ORANGE)
   _draw(c,_map(_corners(20.0,-20.0,40.0,0.0),1.0,0.0,0.0,csy,tx-20.0,dy+csy*ty),k,ORANGE)
}

;; 19. SpinnerTumbleHalfDisc: inner and outer rotations with translation
;; between them, followed by the container's climb and scaleY flip.
@noinline
@effects(all)
fn _tumble_half_disc(dict c,f64 r,f64 t) {
   def f64 k=r/60.0
   def f64 u=_pingpong(t)
   def list uk=[0.0,0.2,0.5,1.0]
   def f64 a=_deg(_pwl(uk,[0.0,0.0,-90.0,-90.0],u))
   def f64 ty=_pwl(uk,[0.0,0.0,0.0,-20.0],u)
   def f64 b=_deg(_pwl(uk,[0.0,0.0,0.0,-90.0],u))
   def f64 cty=_pwl([0.0,0.1,0.5,0.9,1.0],[0.0,0.0,-40.0,-80.0,-80.0],t)
   def f64 csy=t<0.5 ? 1.0 : -1.0
   for i in range(2) {
      def f64 s=1.0-2.0*float(i)
      def list inner=_rotate(_half_disc(s*90.0),s*b,20.0,40.0)
      def list outer=_rotate(_shift(inner,0.0,ty),s*a,20.0,40.0)
      _draw(c,_map(outer,1.0,0.0,0.0,csy,-20.0,40.0-60.0*csy+cty),k,PINK)
   }
}

;; 20. SpinnerFoldHalfDisc: separate pivots at the top and bottom,
;; rotate first, then translate each semicircle in opposite directions.
@noinline
@effects(all)
fn _fold_half_disc(dict c,f64 r,f64 t) {
   def f64 k=r/40.0
   def list tk=[0.0,0.33,0.66,0.90,1.0]
   def f64 tx=_pwl(tk,[0.0,0.0,0.0,-20.0,-20.0],t)
   def f64 ty=_pwl(tk,[0.0,20.0,20.0,20.0,20.0],t)
   def f64 rot=_deg(_pwl(tk,[0.0,0.0,-90.0,-90.0,-90.0],t))
   for i in range(2) {
      def f64 s=1.0-2.0*float(i)
      def list pts=_rotate(_half_disc(s*90.0),rot,20.0,40.0*float(i))
      _draw(c,_shift(pts,s*tx-20.0,s*ty-20.0),k,PINK)
   }
}

;; 21. SpinnerWiperArrow: hinged triangular wipers sweep 180 degrees;
;; the whole pentagonal background flips and then rotates.
@noinline
@effects(all)
fn _wiper_arrow(dict c,f64 r,f64 t) {
   def f64 k=r/44.0
   def f64 wiper=_deg(_pwl([0.0,0.3,0.7,1.0],[0.0,0.0,180.0,180.0],_pingpong(t)))
   def f64 csy=t<0.5 ? 1.0 : -1.0
   def f64 crot=_deg(_pwl([0.0,0.9,1.0],[0.0,0.0,180.0],t))
   def f64 co=cos(crot),si=sin(crot)
   def list bg=[[18.0,0.0],[36.0,17.38],[36.0,36.0],[0.0,36.0],[0.0,17.38]]
   def list left=_rotate([[0.0,18.0],[0.0,36.0],[-18.0,36.0]],wiper,0.0,18.0)
   def list right=_rotate([[36.0,18.0],[54.0,36.0],[36.0,36.0]],-wiper,36.0,18.0)
   for pts in [bg,left,right] {
      _draw(c,_map(_shift(pts,-18.0,-18.0),co,-si,csy*si,csy*co),k,PURPLE)
   }
}

;; 22. SpinnerSkewSquares: two rotating triangular masks, a hexagonal
;; background band and an expanding outline on each pseudo-element.
@noinline
@effects(all)
fn _skew_squares(dict c,f64 r,f64 t) {
   def f64 k=r/47.0
   def f64 skew=_deg(_pwl([0.0,0.5,0.9,1.0],[0.0,0.0,-45.0,-45.0],t))
   def f64 tanx=sin(skew)/cos(skew)
   def f64 degrees=_pwl([0.0,0.4,1.0],[0.0,180.0,180.0],t)
   def f64 rot=_deg(degrees),sf=degrees/180.0
   def f64 dx=-18.0*(1.0+tanx)
   def list hex=[[0.0,0.0],[18.72,0.0],[36.0,17.28],[36.0,36.0],[17.28,36.0],[0.0,18.72]]
   _draw(c,_map(hex,1.0,tanx,0.0,1.0,dx,-18.0),k,TEAL)
   if sf>0.01 {
      def int ink=sp.fade(TEAL,sf)
      def f64 th=3.0*sf*k
      def list left=_rotate(_corners(0.0,18.0,18.0,36.0),rot,0.0,18.0)
      def list right=_rotate(_corners(18.0,0.0,36.0,18.0),rot,36.0,18.0)
      sp.path(c,_scale(_map(left,1.0,tanx,0.0,1.0,dx,-18.0),k,k),th,ink,true)
      sp.path(c,_scale(_map(right,1.0,tanx,0.0,1.0,dx,-18.0),k,k),th,ink,true)
   }
   def list bf=_rotate([[0.0,18.0],[18.0,36.0],[0.0,36.0]],rot,0.0,18.0)
   def list af=_rotate([[18.0,0.0],[36.0,0.0],[36.0,18.0]],rot,36.0,18.0)
   _draw(c,_map(bf,1.0,tanx,0.0,1.0,dx,-18.0),k,TEAL)
   _draw(c,_map(af,1.0,tanx,0.0,1.0,dx,-18.0),k,TEAL)
}

;; 23. SpinnerStretchSquares: opposite diagonal slides, with each
;; square stretching around its outside edge.
@noinline
@effects(all)
fn _stretch_squares(dict c,f64 r,f64 t) {
   def f64 k=r/60.0
   def list kk=[0.0,0.1,0.33,0.66,0.9,1.0]
   def f64 tx=_pwl(kk,[0.0,0.0,20.0,20.0,20.0,20.0],t)
   def f64 ty=_pwl(kk,[0.0,0.0,0.0,-20.0,-20.0,-20.0],t)
   def f64 sx=_pwl(kk,[1.0,1.0,1.0,1.0,0.5,0.5],t)
   def f64 sy=_pwl(kk,[1.0,1.0,1.0,1.0,2.0,2.0],t)
   def list sq=_corners(0.0,0.0,40.0,40.0)
   for i in range(2) {
      def f64 s=1.0-2.0*float(i)
      def list pts=_scale(sq,sx,sy,40.0*float(i),20.0)
      _draw(c,_shift(pts,s*tx-20.0,s*ty-20.0),k,ORANGE)
   }
}

;; The pie wedges are clipped to the original expanding circular mask.
;; Preserve the upstream fan triangulation (20 triangles per wedge).
fn _pie_point(f64 cx,f64 cy,f64 a,f64 ro,f64 k) list {
   mut f64 x=cx+sin(a)*40.0,y=cy-cos(a)*40.0
   def f64 d=sqrt(x*x+y*y)
   if d>ro { x=x*ro/d y=y*ro/d }
   [x*k,y*k]
}

;; 24. SpinnerTriPie: three wedges bloom outward, turn together and close.
@noinline
@effects(all)
fn _tri_pie(dict c,f64 r,f64 t) {
   def f64 k=r/28.0
   mut f64 e=0.0,rot=0.0
   if t<1.0/3.0 { e=8.0*_ease(t*3.0) }
   elif t<2.0/3.0 { e=8.0 rot=PI*_ease(t*3.0-1.0) }
   else { e=8.0*(1.0-_ease(t*3.0-2.0)) rot=PI }
   def f64 co=cos(rot),si=sin(rot),ro=20.0+e
   def list offsets=[[1.0,-1.0],[0.0,1.0],[-1.0,-1.0]]
   for w in range(3) {
      def f64 bx=e*float(offsets[w][0]),by=e*float(offsets[w][1])
      def f64 cx=bx*co-by*si,cy=bx*si+by*co
      def list centre=[cx*k,cy*k]
      def f64 a0=_deg(float(w)*120.0+1.0)+rot
      def f64 a1=_deg(float(w)*120.0+120.0)+rot
      mut list prev=_pie_point(cx,cy,a0,ro,k)
      for i in range(1,21) {
         def list p=_pie_point(cx,cy,a0+(a1-a0)*float(i)/20.0,ro,k)
         sp.poly(c,[centre,prev,p],PINK)
         prev=p
      }
   }
}

@noinline
@effects(all)
fn _shuffle_rect(dict c,f64 x0,f64 y0,f64 x1,f64 y1,f64 ty,f64 k) {
   def f64 a=max(x0,0.0),b=max(y0,0.0),d=min(x1,60.0),e=min(y1,60.0)
   if d<=a || e<=b { return }
   sp.rect(c,(a-30.0)*k,(b+ty-30.0)*k,(d-30.0)*k,(e+ty-30.0)*k,PURPLE)
}

;; 25. SpinnerShuffleBars: two interlocking combs slide apart and
;; their middle-band tiles shuffle one cell before rejoining.
@noinline
@effects(all)
fn _shuffle_bars(dict c,f64 r,f64 t) {
   def f64 k=r/42.0
   def f64 v=_pwl([0.0,0.1,0.33,0.66,0.9,1.0],[0.0,0.0,-12.0,-12.0,0.0,0.0],t)
   def f64 ramp=_pwl([0.0,0.33,0.66,1.0],[0.0,0.0,1.0,1.0],t)
   for i in range(2) {
      def f64 s0=-float(i),s1=1.0-2.0*float(i)
      def f64 ty=s1*v
      def f64 y=-s0*40.0,x=(s0+ramp)*(-20.0)
      _shuffle_rect(c,0.0,y,60.0,y+20.0,ty,k)
      _shuffle_rect(c,x,20.0,x+20.0,40.0,ty,k)
      _shuffle_rect(c,x+40.0,20.0,x+60.0,40.0,ty,k)
   }
}

;; 26. SpinnerHingeTumble: square and two triangular flaps pivot at
;; the shared top-right corner, with the original half-cycle snap.
@noinline
@effects(all)
fn _hinge_tumble(dict c,f64 r,f64 t) {
   def f64 k=r/(20.0*1.41421356)
   mut f64 rot=0.0
   if t>=0.9 { rot=PI+PI*(t-0.9)/0.1 }
   elif t>=0.5 { rot=PI }
   def f64 flap=_deg(_pwl([0.0,0.3,0.7,1.0],[0.0,0.0,90.0,90.0],_pingpong(t)))
   _draw(c,_rotate(_corners(-20.0,0.0,0.0,20.0),rot),k,PURPLE)
   _draw(c,_rotate([[-20.0,-20.0],[0.0,0.0],[-20.0,0.0]],rot+flap),k,PURPLE)
   _draw(c,_rotate([[0.0,0.0],[20.0,20.0],[0.0,20.0]],rot-flap),k,PURPLE)
}

;; 27. SpinnerDiagonalFlip: one triangle slides its third vertex
;; while the mirrored twin rotates about (40,40); container flips at .66.
@noinline
@effects(all)
fn _diagonal_flip(dict c,f64 r,f64 t) {
   def f64 k=r/(20.0*2.23606798)
   mut f64 y2=40.0
   if t>=0.33 && t<0.66 { y2=40.0-40.0*(t-0.33)/(0.66-0.33) }
   def f64 ta=_deg(_pwl([0.0,0.1,0.33,0.66,0.9,1.0],[90.0,90.0,0.0,0.0,90.0,90.0],t))
   def f64 sy=t<0.66 ? 1.0 : -1.0
   def list tri=[[0.0,0.0],[0.0,40.0],[40.0,y2]]
   _draw(c,_map(tri,1.0,0.0,0.0,sy,-40.0,-20.0*sy),k,TEAL)
   def list pts=_rotate(tri,ta,40.0,40.0)
   _draw(c,_map(pts,-1.0,0.0,0.0,sy,40.0,-20.0*sy),k,TEAL)
}

;; 29. SpinnerMarchGrid: the eight perimeter squares move one cell
;; around the expanded ring; the ninth square remains at the centre.
@noinline
@effects(all)
fn _march_grid(dict c,f64 r,f64 t) {
   def f64 k=r/32.5
   def f64 w=_pwl([0.0,0.35,0.65,1.0],[45.0,65.0,65.0,45.0],t)
   def f64 m=_pwl([0.0,0.4,0.6,1.0],[0.0,0.0,1.0,1.0],t)
   def f64 d=w*0.5-8.0
   def list rx=[-1.0,-1.0,-1.0,0.0,1.0,1.0,1.0,0.0]
   def list ry=[-1.0,0.0,1.0,1.0,1.0,0.0,-1.0,-1.0]
   for i in range(8) {
      def int j=(i+1)%8
      def f64 x=sp.lerp(float(rx[i]),float(rx[j]),m)*d
      def f64 y=sp.lerp(float(ry[i]),float(ry[j]),m)*d
      sp.rect(c,(x-8.0)*k,(y-8.0)*k,(x+8.0)*k,(y+8.0)*k,ORANGE)
   }
   sp.rect(c,-8.0*k,-8.0*k,8.0*k,8.0*k,ORANGE)
}

;; 30. SpinnerSpinBars: three bars spread, quarter-turn and repack.
@noinline
@effects(all)
fn _spin_bars(dict c,f64 r,f64 t) {
   def f64 k=r/39.53
   def f64 w=_pwl([0.0,0.35,0.65,1.0],[45.0,65.0,65.0,45.0],t)
   def f64 angle=_deg(_pwl([0.0,0.4,0.6,1.0],[0.0,0.0,90.0,90.0],t))
   def f64 d=w*0.5-8.0
   for i in range(3) {
      def f64 x=(float(i)-1.0)*d
      _draw(c,_rotate(_corners(x-8.0,-22.5,x+8.0,22.5),angle),k,PURPLE)
   }
}

;; 31. SpinnerMorphDots: six tiles grow into full-width bars; their
;; x-fractions change while the bars hide the horizontal repositioning.
@noinline
@effects(all)
fn _morph_dots(dict c,f64 r,f64 t) {
   def f64 k=r/30.0,p=_pingpong(t)
   def f64 sw=_pwl([0.0,0.2,0.4,0.6,0.8,1.0],[20.0,20.0,60.0,60.0,20.0,20.0],p)
   def list fx0=[0.0,1.0,0.5,0.5,0.0,1.0]
   def list fy=[0.0,0.0,0.5,0.5,1.0,1.0]
   def list fx1=[0.5,0.5,0.0,1.0,0.5,0.5]
   for i in range(6) {
      def f64 a=float(fx0[i]),b=float(fx1[i])
      def f64 fx=_pwl([0.0,0.4,0.6,1.0],[a,a,b,b],p)
      def f64 x=fx*(60.0-sw)+sw*0.5-30.0,y=float(fy[i])*40.0-20.0
      sp.rect(c,(x-sw*0.5)*k,(y-10.0)*k,(x+sw*0.5)*k,(y+10.0)*k,PURPLE)
   }
}

;; 32. SpinnerCombDiscs: alternate 5px strips of two circular masks,
;; each strip retaining the original eight samples per curved side.
@noinline
@effects(all)
fn _comb_disc(dict c,f64 k,f64 tx,f64 angle,int parity) {
   def f64 co=cos(angle),si=sin(angle)
   for band in range(5) {
      def int i=parity+2*band
      def f64 y0=max(float(i)*5.0-25.0,-25.0),y1=min(float(i+1)*5.0-25.0,25.0)
      if y1<=y0 { continue }
      mut list pts=[]
      for side in range(2) {
         def f64 s=1.0-2.0*float(side)
         for j in range(9) {
            def f64 u=float(side)+s*float(j)/8.0
            def f64 y=y0+(y1-y0)*u,x=s*sqrt(max(0.0,625.0-y*y))
            pts=pts.append([(x*co-y*si+tx)*k,(x*si+y*co)*k])
         }
      }
      sp.poly(c,pts,PINK)
   }
}

@noinline
@effects(all)
fn _comb_discs(dict c,f64 r,f64 t) {
   def f64 k=r/50.0
   def list tk=[0.0,0.1,0.35,0.66,0.9,1.0]
   def f64 tx=_pwl(tk,[0.0,0.0,25.0,25.0,0.0,0.0],t)
   def f64 angle=_deg(_pwl(tk,[0.0,0.0,0.0,180.0,180.0,180.0],t))
   _comb_disc(c,k,tx,angle,0)
   _comb_disc(c,k,-tx,-angle,1)
}

@noinline
@effects(all)
fn render(str name,dict c,dict o) bool {
   def f64 time=float(c["time"])*sp.num(o,"speed",1.0)
   def f64 r=float(c["radius"])
   def int mode=int(sp.num(o,"mode",0.0))
   if name=="SpinnerWalkBlocks" { _walk_blocks(c,r,_phase(time,1.5,mode)) return true }
   if name=="SpinnerTumbleHalfDisc" { _tumble_half_disc(c,r,_phase(time,2.0,mode)) return true }
   if name=="SpinnerFoldHalfDisc" { _fold_half_disc(c,r,_phase(time,2.0,mode)) return true }
   if name=="SpinnerWiperArrow" { _wiper_arrow(c,r,_phase(time,2.0,mode)) return true }
   if name=="SpinnerSkewSquares" { _skew_squares(c,r,_phase(time,1.5,mode)) return true }
   if name=="SpinnerStretchSquares" { _stretch_squares(c,r,_phase(time,2.0,mode)) return true }
   if name=="SpinnerTriPie" { _tri_pie(c,r,_phase(time,2.0,mode)) return true }
   if name=="SpinnerShuffleBars" { _shuffle_bars(c,r,_phase(time,2.0,mode)) return true }
   if name=="SpinnerHingeTumble" { _hinge_tumble(c,r,_phase(time,2.0,mode)) return true }
   if name=="SpinnerDiagonalFlip" { _diagonal_flip(c,r,_phase(time,1.5,mode)) return true }
   if name=="SpinnerMarchGrid" { _march_grid(c,r,_phase(time,1.0,mode)) return true }
   if name=="SpinnerSpinBars" { _spin_bars(c,r,_phase(time,1.5,mode)) return true }
   if name=="SpinnerMorphDots" { _morph_dots(c,r,_phase(time,4.0,mode)) return true }
   if name=="SpinnerCombDiscs" { _comb_discs(c,r,_phase(time,1.5,mode)) return true }
   false
}
