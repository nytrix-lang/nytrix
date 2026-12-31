;; Pure geometry for the wheel/triangle HSV picker. Draw, hit test and
;; inverse color mapping share the same vertices and radii.
module core.os.render.viewer.interface.toolkit.colors(wheel_layout,vertices,ring_hit,triangle_hit,hue_at,point_at,sv_at)
use core
use core.math (min,max,clamp,sin,cos,atan2,sqrt)

def TAU=6.283185307179586
def HALF_PI=1.5707963267948966

fn wheel_layout(f64 x,f64 y,f64 w,f64 h,f64 scale=1.0) list {
   def outer=max(1.0,min(w,h)*0.5-max(3.0,5.0*scale))
   def inner=max(0.5,outer-min(outer*0.28,max(8.0,13.0*scale)))
   [x+w*0.5,y+h*0.5,outer,inner,max(0.25,inner-min(inner*0.25,max(2.0,5.0*scale)))]
}

fn vertices(list g) list {
   def x=float(g[0]),y=float(g[1]),r=float(g[4])
   ;; Hue at top, white at lower left, black at lower right.
   [[x,y-r],[x-r*0.8660254037844386,y+r*0.5],[x+r*0.8660254037844386,y+r*0.5]]
}

fn ring_hit(list g,f64 x,f64 y) bool {
   def dx=x-float(g[0]),dy=y-float(g[1])
   def d=dx*dx+dy*dy
   d>=float(g[3])*float(g[3]) && d<=float(g[2])*float(g[2])
}

fn hue_at(list g,f64 x,f64 y,f64 fallback=0.0) f64 {
   def dx=x-float(g[0]),dy=y-float(g[1])
   if dx*dx+dy*dy<0.000001 { return fallback }
   def h=(atan2(dy,dx)+HALF_PI)/TAU
   h<0.0 ? h+1.0 : h>=1.0 ? h-1.0 : h
}

fn _weights(list t,f64 x,f64 y) list {
   def ax=float(t[0][0]),ay=float(t[0][1])
   def bx=float(t[1][0]),by=float(t[1][1])
   def cx=float(t[2][0]),cy=float(t[2][1])
   def d=(by-cy)*(ax-cx)+(cx-bx)*(ay-cy)
   if abs(d)<0.000001 { return [0.0,0.0,1.0] }
   def a=((by-cy)*(x-cx)+(cx-bx)*(y-cy))/d
   def b=((cy-ay)*(x-cx)+(ax-cx)*(y-cy))/d
   [a,b,1.0-a-b]
}

fn triangle_hit(list g,f64 x,f64 y) bool {
   def w=_weights(vertices(g),x,y)
   float(w[0])>=-0.000001 && float(w[1])>=-0.000001 && float(w[2])>=-0.000001
}

fn point_at(list g,f64 s,f64 v) list {
   s=clamp(s,0.0,1.0)
   v=clamp(v,0.0,1.0)
   def t=vertices(g)
   def a=s*v,b=(1.0-s)*v,c=1.0-v
   [a*float(t[0][0])+b*float(t[1][0])+c*float(t[2][0]),
      a*float(t[0][1])+b*float(t[1][1])+c*float(t[2][1])]
}

fn _nearest(list a,list b,f64 x,f64 y) list {
   def ax=float(a[0]),ay=float(a[1]),dx=float(b[0])-ax,dy=float(b[1])-ay
   def t=clamp(((x-ax)*dx+(y-ay)*dy)/max(0.000001,dx*dx+dy*dy),0.0,1.0)
   [ax+dx*t,ay+dy*t]
}

fn sv_at(list g,f64 x,f64 y,f64 sat_at_black=0.0) list {
   def t=vertices(g)
   mut w=_weights(t,x,y)
   if float(w[0])<0.0 || float(w[1])<0.0 || float(w[2])<0.0 {
      ;; Clamp an owned drag to the nearest point on the perimeter, rather
      ;; than jumping to a vertex or changing hue in the surrounding ring.
      mut best=1e30
      mut px=x,py=y
      for i in range(3) {
         def p=_nearest(t[i],t[(i+1)%3],x,y)
         def dx=float(p[0])-x,dy=float(p[1])-y
         def d=dx*dx+dy*dy
         if d<best { best=d px=float(p[0]) py=float(p[1]) }
      }
      w=_weights(t,px,py)
   }
   def a=max(0.0,float(w[0])),b=max(0.0,float(w[1]))
   def v=clamp(a+b,0.0,1.0)
   [v<=0.000001 ? clamp(sat_at_black,0.0,1.0) : clamp(a/v,0.0,1.0),v]
}
