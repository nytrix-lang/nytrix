;; A single-level gate view. Project destination collision geometry back onto
;; the entry plane. Keeping the projection on the near side of the wall lets
;; the normal scene depth test occlude the aperture and the coloured rim.
module core.os.render.viewer.engine.world.parts.window(draw,project,release,set_live)
use core
use core.math (sin,cos,sqrt,abs)
use core.math.physics.bvh (read_f,write_f,face,triangle,BVH_ROOT,stride,low,high)
use core.os.render.viewer.graphics.geometry.vector as v
use core.os.render.viewer.engine.world.parts.solid as solid

;; Coordinates are source-right, up and distance beyond the exit.
fn project(list eye,list point) list {
   def f64 d=float(eye[2]),z=float(point[2]),t=d/(d+z)
   [float(eye[0])+(float(point[0])-float(eye[0]))*t,
      float(eye[1])+(float(point[1])-float(eye[1]))*t,t]
}

;; A gate frame is [origin, normal, side]. Its third axis is n x side:
;; world up for a wall ring, along the ring for a floor or ceiling one.
;; Each gate maps through its own axis, so the sign cancels across a pair
;; and walls project exactly as with world up.
fn _up(list g) list {
   def n=g[1],s=g[2]
   [float(n[1])*float(s[2])-float(n[2])*float(s[1]),float(n[2])*float(s[0])-float(n[0])*float(s[2]),float(n[0])*float(s[1])-float(n[1])*float(s[0])]
}

@inline
fn _put(ptr p,int k,f64 x,f64 y,f64 z) {
   write_f(p,k,x) write_f(p,k+1,y) write_f(p,k+2,z)
}

;; Two 32-corner scratch polygons. A convex quad cut by 25 half-spaces
;; cannot exceed 29 vertices. Skip any plane that contains the polygon.
fn _clip(ptr p,int count,f64 x,f64 y,f64 z,f64 bound) int {
   mut int prev=count-3,i=0,out=96
   mut f64 da=x*read_f(p,prev)+y*read_f(p,prev+1)+z*read_f(p,prev+2)-bound
   while i<count {
      def f64 bx=read_f(p,i),by=read_f(p,i+1),bz=read_f(p,i+2)
      def f64 db=x*bx+y*by+z*bz-bound
      if (da>0.0)!=(db>0.0) {
         def f64 t=db/(db-da)
         _put(p,out,bx+t*(read_f(p,prev)-bx),by+t*(read_f(p,prev+1)-by),bz+t*(read_f(p,prev+2)-bz))
         out+=3
      }
      if db<=0.0 { _put(p,out,bx,by,bz) out+=3 }
      prev=i da=db i+=3
   }
   if out>96 { memcpy(p,ptr_add(p,768),(out-96)*8) }
   out-96
}

fn _surface(ptr p,int n,list src,list up,list eye,list tint) {
   ;; Inverse depth is affine on the projected triangle. Compress it
   ;; into 16 mm without shifting the apparent image along the eye ray.
   def f64 ox=src[0][0],oy=src[0][1],oz=src[0][2]
   def f64 sx=src[2][0],sy=src[2][1],sz=src[2][2],nx=src[1][0],ny=src[1][1],nz=src[1][2]
   def f64 ux=up[0],uy=up[1],uz=up[2]
   def f64 ex=eye[0],ey=eye[1],d=eye[2]
   def int color=solid.pack(tint)
   mut int i=0
   while i<n {
      def f64 depth=0.016*read_f(p,i+2),shift=depth/d
      def f64 x=read_f(p,i)*(1.0-shift)+ex*shift,y=read_f(p,i+1)*(1.0-shift)+ey*shift
      _put(p,i,ox+sx*x+ux*y+nx*depth,oy+sy*x+uy*y+ny*depth,oz+sz*x+uz*y+nz*depth)
      if i>=6 {
         solid.vertex(read_f(p,0),read_f(p,1),read_f(p,2),color)
         solid.vertex(read_f(p,i-3),read_f(p,i-2),read_f(p,i-1),color)
         solid.vertex(read_f(p,i),read_f(p,i+1),read_f(p,i+2),color)
      }
      i+=3
   }
}

fn _face(ptr p,int count,list src,list up,list eye,list tint) {
   mut int n=count
   if read_f(p,2)<0.002 || read_f(p,5)<0.002 || read_f(p,8)<0.002 || (n==12 && read_f(p,11)<0.002) {
      n=_clip(p,n,0.0,0.0,-1.0,-0.002)
      if n<9 { return }
   }
   def f64 ex=float(eye[0]),ey=float(eye[1]),d=float(eye[2])
   mut f64 lx=1e6,hx= -1e6,ly=1e6,hy= -1e6,extent=0.0
   mut int i=0
   while i<n {
      def f64 t=d/(d+read_f(p,i+2)),x=ex+(read_f(p,i)-ex)*t,y=ey+(read_f(p,i+1)-ey)*t
      lx=low(lx,x) hx=high(hx,x) ly=low(ly,y) hy=high(hy,y)
      extent=high(extent,x*x/0.3364+y*y/1.0816)
      _put(p,i,x,y,t)
      i+=3
   }
   if lx>0.58 || hx< -0.58 || ly>1.04 || hy< -1.04 { return }
   if extent>0.97 {
      mut int plane=192
      while plane<240 {
         def f64 x=read_f(p,plane),y=read_f(p,plane+1)
         if x*(x>0.0 ? hx : lx)+y*(y>0.0 ? hy : ly)>0.995 {
            n=_clip(p,n,x,y,0.0,0.995)
            if n<9 { return }
         }
         plane+=2
      }
   }
   _surface(p,n,src,up,eye,tint)
}

fn _local(list dst,list up,f64 x,f64 y,f64 z) list {
   def d=[x-float(dst[0][0]),y-float(dst[0][1]),z-float(dst[0][2])]
   [-v.vdot(d,dst[2]),v.vdot(d,up),v.vdot(d,dst[1])]
}

mut ptr _scratch=0

fn release() {
   if _scratch { free(_scratch) _scratch=0 }
}

;; The engine shows the real view through the gates (GL scene captures), so
;; the drawn stand-in is not needed.
mut bool live=false

fn set_live(bool on) { live=on }

fn draw(int slot,ptr tree,list camera,list forward,list src,list dst,list crates) {
   if live || !tree || read_f(tree,2)==0.0 || camera.len!=3 || dst.len!=3 { return }
   def delta=v.vsub(camera,src[0])
   def f64 d=v.vdot(delta,src[1])
   if d<0.08 || d>55.0 { return }
   def su=_up(src),du=_up(dst)
   def f64 ex=v.vdot(delta,src[2]),ey=v.vdot(delta,su)
   def eye=[ex,ey,d]
   if !_scratch { _scratch=malloc(240*8) }
   def ptr scratch=_scratch
   if !scratch { return }
   for i in range(24) {
      def f64 a=6.283185307*float(i)/24.0
      write_f(scratch,192+i*2,cos(a)/0.58) write_f(scratch,193+i*2,sin(a)/1.04)
      _put(scratch,i*3,0.58*cos(a),1.04*sin(a),0.0)
   }
   ;; Rasterize again when either gate moves, the eye moves by more
   ;; than a few millimetres, or the view direction changes materially.
   def key=[tree,src,dst,int(ex*160.0),int(ey*160.0),int(d*160.0),
      int(float(forward[0])*20.0),int(float(forward[1])*20.0),int(float(forward[2])*20.0)]
   if !solid.begin_cache(slot,key) {
      _surface(scratch,72,src,su,eye,[0.44,0.71,0.88,1])
      ;; Skip whole BVH subtrees outside the off-axis window frustum.
      mut int node=BVH_ROOT
      def int end=int(read_f(tree,node+8))
      def f64 fx= -ex/d,fy= -ey/d
      def f64 ox=dst[0][0],oy=dst[0][1],oz=dst[0][2],nx=dst[1][0],ny0=dst[1][1],nz=dst[1][2],sx=dst[2][0],sy=dst[2][1],sz=dst[2][2]
      def f64 ux=du[0],uy=du[1],uz=du[2]
      ;; At arm's length the oval extends far beyond the screen. Reject
      ;; subtrees behind the viewer or outside a conservative camera cone.
      def f64 ax=v.vdot(forward,src[2]),ay=v.vdot(forward,su),az= -v.vdot(forward,src[1])
      while node<end {
         def f64 x=read_f(tree,node),y=read_f(tree,node+1),z=read_f(tree,node+2)
         def f64 rx=(read_f(tree,node+3)-x)*0.5,ry=(read_f(tree,node+4)-y)*0.5,rz=(read_f(tree,node+5)-z)*0.5
         def f64 dx=x+rx-ox,dy=y+ry-oy,dz=z+rz-oz,mx= -dx*sx-dy*sy-dz*sz,my=dx*ux+dy*uy+dz*uz
         def f64 depth=dx*nx+dy*ny0+dz*nz,r=rx*abs(nx)+ry*abs(ny0)+rz*abs(nz),far=depth+r
         def f64 rs=rx*abs(sx)+ry*abs(sy)+rz*abs(sz),ru=rx*abs(ux)+ry*abs(uy)+rz*abs(uz)
         def f64 vx=mx-ex,vy=my-ey,vz=depth+d
         def f64 view=vx*ax+vy*ay+vz*az+1.5*sqrt(rx*rx+ry*ry+rz*rz)
         if view<0.0 || view*view<0.23*(vx*vx+vy*vy+vz*vz) || far<0.002 || depth-r>18.0 || abs(dx)>18.0+rx || abs(dy)>18.0+ry || abs(dz)>18.0+rz || abs(mx-fx*depth)>rs+r*abs(fx)+0.58*(1.0+far/d) ||
         abs(my-fy*depth)>ru+r*abs(fy)+1.04*(1.0+far/d) {
            node=int(read_f(tree,node+8))
            continue
         }
         def int count=int(read_f(tree,node+7))
         if count>0 {
            mut int k=face(tree,int(read_f(tree,node+6)))
            for i in range(count) {
               ;; Reject a triangle outside the camera cone before projecting
               ;; and clipping it. A BVH leaf can straddle the full room.
               def f64 cx=read_f(tree,k)+read_f(tree,k+3)+read_f(tree,k+6)-3.0*ox
               def f64 cy=read_f(tree,k+1)+read_f(tree,k+4)+read_f(tree,k+7)-3.0*oy
               def f64 cz=read_f(tree,k+2)+read_f(tree,k+5)+read_f(tree,k+8)-3.0*oz
               def f64 tx= -cx*sx-cy*sy-cz*sz-3.0*ex,ty=cx*ux+cy*uy+cz*uz-3.0*ey,tz=cx*nx+cy*ny0+cz*nz+3.0*d
               def f64 ahead=tx*ax+ty*ay+tz*az
               if ahead<0.0 || ahead*ahead<0.30*(tx*tx+ty*ty+tz*tz) {
                  mut f64 radius=0.0
                  for corner in [0,3,6] {
                     def f64 u=3.0*(read_f(tree,k+corner)-ox)-cx
                     def f64 v0=3.0*(read_f(tree,k+corner+1)-oy)-cy
                     def f64 w=3.0*(read_f(tree,k+corner+2)-oz)-cz
                     radius=high(radius,u*u+v0*v0+w*w)
                  }
                  if ahead+1.55*sqrt(radius)<0.54*sqrt(tx*tx+ty*ty+tz*tz) { k+=triangle continue }
               }
               mut int j=0
               while j<9 {
                  def f64 px=read_f(tree,k+j)-ox,py=read_f(tree,k+j+1)-oy,pz=read_f(tree,k+j+2)-oz
                  _put(scratch,j,-px*sx-py*sy-pz*sz,px*ux+py*uy+pz*uz,px*nx+py*ny0+pz*nz)
                  j+=3
               }
               def f64 ny=read_f(tree,k+10),sun=0.72+0.22*ny+0.14*read_f(tree,k+9)
               def base=ny>0.64 ? (read_f(scratch,1)< -1.32 ? [0.29,0.51,0.26] : [0.55,0.59,0.59]) : [0.49,0.58,0.64]
               _face(scratch,9,src,su,eye,v.vscale(base,sun))
               k+=triangle
            }
         }
         node+=stride
      }
      solid.end_cache(slot,key)
   }
   for box in crates {
      mut list corners=[]
      for p in box { corners=corners.append(_local(dst,du,p[0],p[1],p[2])) }
      for row in [[0,1,2,3],[4,5,6,7],[0,1,5,4],[2,3,7,6],[1,2,6,5],[0,3,7,4]] {
         for i in range(4) {
            def at=corners[row[i]]
            _put(scratch,3*i,at[0],at[1],at[2])
         }
         _face(scratch,12,src,su,eye,row[0]==2 ? [0.35,0.81,0.69] : [0.12,0.27,0.31])
      }
   }
}
