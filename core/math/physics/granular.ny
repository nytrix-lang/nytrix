;; Granular grains: the CPU reference of vk/compute/grains (shader
;; etc/assets/shaders/grains.comp.glsl) and the shared state/parameter
;; layout. Position-based: each substep predicts under gravity, bins the
;; predictions into a hashed grid of 2r cells, resolves grain overlaps with
;; one Jacobi pass (pair friction cancels tangential slip inside the static
;; cone, so piles keep an angle of repose), then the floor, tray walls, one
;; sphere and one box, and finally derives velocity from the displacement.
;;
;; State: 4n vec4 (f32): X (pos, w = spawn frame) [0,n), V [n,2n),
;; prediction P0 [2n,3n), solved P1 [3n,4n). Grains whose spawn frame is
;; still ahead wait parked and take no part.
;;
;; Parameter block (PARAM_BYTES, the shader's push constants): u32 mode,
;; count, mask, tick, src, dst, emit, pad; then vec4 camera right (w sprite
;; radius), camera up (w substep dt), tray x0 x1 z0 z1, sphere (centre,
;; radius), box centre (w floor y), box half extents (w grain radius),
;; physics (gravity, static mu, kinetic mu, velocity keep).
module core.math.physics.granular(PARAM_BYTES,STATE_STRIDE,table_size,params,seed_column,seed_pour,step_cpu,stats)
use core
use core.math (sqrt,floor,sin,cos,abs)

def int PARAM_BYTES=144
def int STATE_STRIDE=64

fn table_size(int n) int {
   "Hash table entries: the power of two at or above 2n (min 64)."
   mut int t=64
   while t<2*n { t*=2 }
   t
}

fn params(ptr p,int n,list tray,list sphere,list box,list half,f64 floor_y,f64 radius,f64 dt) {
   "Fill the parameter block for n grains. tray [x0,x1,z0,z1], sphere [x,y,z,r], box centre [x,y,z] and half extents [hx,hy,hz]."
   memset(p,0,PARAM_BYTES)
   store32(p,n,4) store32(p,table_size(n)-1,8)
   store32_f32(p,1.0,32) store32_f32(p,radius*1.15,44)
   store32_f32(p,1.0,52) store32_f32(p,dt,60)
   for k in range(4) { store32_f32(p,float(tray[k]),64+4*k) store32_f32(p,float(sphere[k]),80+4*k) }
   for k in range(3) { store32_f32(p,float(box[k]),96+4*k) store32_f32(p,float(half[k]),112+4*k) }
   store32_f32(p,floor_y,108) store32_f32(p,radius,124)
   store32_f32(p,9.81,128) store32_f32(p,0.9,132) store32_f32(p,0.6,136) store32_f32(p,0.995,140)
}

fn _put(ptr s,int i,f64 x,f64 y,f64 z,f64 w) {
   store32_f32(s,x,i*16) store32_f32(s,y,i*16+4) store32_f32(s,z,i*16+8) store32_f32(s,w,i*16+12)
}

fn seed_column(ptr s,int n,f64 cx,f64 cz,f64 floor_y,f64 radius) f64 {
   "A cylinder of n grains standing on the floor, all live at frame 0. Returns its radius."
   memset(s,0,n*STATE_STRIDE)
   def f64 gap=radius*2.05
   ;; Height about 2.5 radii: n = (pi R^2 / gap^2) (2.5 R / gap).
   def f64 big=(float(n)*gap*gap*gap/(2.5*3.14159265))
   mut f64 rad=0.05
   while rad*rad*rad<big { rad+=0.005 }
   def int side=int(rad/gap)+1
   mut int i=0
   mut int layer=0
   while i<n && layer<100000 {
      def f64 y=floor_y+radius*1.02+float(layer)*gap
      ;; Alternate layers shift half a gap so stacks interlock.
      def f64 shift=(layer%2)==1 ? gap*0.5 : 0.0
      for a in range(2*side+1) {
         for b in range(2*side+1) {
            if i>=n { break }
            def f64 dx=float(a-side)*gap+shift,dz=float(b-side)*gap+shift
            if dx*dx+dz*dz>rad*rad { continue }
            ;; A hair of deterministic jitter breaks the lattice symmetry.
            def f64 j=0.02*radius*sin(float(i)*1.7)
            _put(s,i,cx+dx+j,y,cz+dz-j,0.0)
            i+=1
         }
      }
      layer+=1
   }
   rad
}

fn seed_pour(ptr s,int n,list nozzles,f64 radius,f64 speed) {
   "Grains leave each [x,y,z,disc radius] nozzle in turn, one disc per nozzle per frame, at speed downward."
   memset(s,0,n*STATE_STRIDE)
   def int k=nozzles.len
   mut int i=0
   mut int frame=0
   while i<n {
      for z in range(k) {
         def list nz=nozzles[z]
         def f64 disc=float(nz[3])
         ;; Sunflower disc of grains 2.2 r apart.
         def int per=int(disc*disc/(1.1*radius*1.1*radius))+1
         for m in range(per) {
            if i>=n { break }
            def f64 rr=disc*sqrt((float(m)+0.5)/float(per)),ang=float(m)*2.39996+float(frame)*0.7
            _put(s,i,float(nz[0])+rr*cos(ang),float(nz[1]),float(nz[2])+rr*sin(ang),float(frame))
            _put(s,n+i,0.0,-speed,0.0,0.0)
            i+=1
         }
      }
      frame+=1
   }
}

fn _g(ptr s,int i,int c) f64 { load32_f32(s,i*16+c*4) }

fn _cell(f64 v,f64 h) int { int(floor(v/h)) }

fn _hash(int x,int y,int z,int mask) int {
   ((((x*73856093)&0xffffffff)^((y*19349663)&0xffffffff)^((z*83492791)&0xffffffff)))&mask
}

fn _rub(list p,list x,f64 nx,f64 ny,f64 nz,f64 pen,f64 mus,f64 muk) list {
   def f64 dx=float(p[0])-float(x[0]),dy=float(p[1])-float(x[1]),dz=float(p[2])-float(x[2])
   def f64 dn=dx*nx+dy*ny+dz*nz
   def f64 tx=dx-dn*nx,ty=dy-dn*ny,tz=dz-dn*nz
   def f64 lt=sqrt(tx*tx+ty*ty+tz*tz)
   if lt<1e-9 { return p }
   mut f64 k=1.0
   if lt>=mus*pen { k=muk*pen/lt if k>1.0 { k=1.0 } }
   [float(p[0])-tx*k,float(p[1])-ty*k,float(p[2])-tz*k]
}

fn _statics(ptr pr,list p0,list x) list {
   def f64 r=load32_f32(pr,124)
   def f64 mus=load32_f32(pr,132),muk=load32_f32(pr,136)
   mut list p=p0
   def f64 fy=load32_f32(pr,108)+r
   if float(p[1])<fy { def f64 pen=fy-float(p[1]) p=_rub([p[0],fy,p[2]],x,0.0,1.0,0.0,pen,mus,muk) }
   def f64 x0=load32_f32(pr,64)+r,x1=load32_f32(pr,68)-r,z0=load32_f32(pr,72)+r,z1=load32_f32(pr,76)-r
   mut f64 px=float(p[0]),pz=float(p[2])
   if px<x0 { px=x0 } if px>x1 { px=x1 } if pz<z0 { pz=z0 } if pz>z1 { pz=z1 }
   p=[px,p[1],pz]
   def f64 sx=load32_f32(pr,80),sy=load32_f32(pr,84),sz=load32_f32(pr,88),rr=load32_f32(pr,92)+r
   def f64 dx=float(p[0])-sx,dy=float(p[1])-sy,dz=float(p[2])-sz
   def f64 l=sqrt(dx*dx+dy*dy+dz*dz)
   if l<rr && l>1e-6 { p=_rub([sx+dx/l*rr,sy+dy/l*rr,sz+dz/l*rr],x,dx/l,dy/l,dz/l,rr-l,mus,muk) }
   def f64 qx=float(p[0])-load32_f32(pr,96),qy=float(p[1])-load32_f32(pr,100),qz=float(p[2])-load32_f32(pr,104)
   def f64 ax=load32_f32(pr,112)+r-abs(qx),ay=load32_f32(pr,116)+r-abs(qy),az=load32_f32(pr,120)+r-abs(qz)
   if ax>0.0 && ay>0.0 && az>0.0 {
      mut f64 nx=0.0,ny=0.0,nz=0.0,pen=0.0
      if ax<ay && ax<az { nx=qx<0.0 ? -1.0 : 1.0 pen=ax }
      elif ay<az { ny=qy<0.0 ? -1.0 : 1.0 pen=ay }
      else { nz=qz<0.0 ? -1.0 : 1.0 pen=az }
      p=_rub([float(p[0])+nx*pen,float(p[1])+ny*pen,float(p[2])+nz*pen],x,nx,ny,nz,pen,mus,muk)
   }
   p
}

fn step_cpu(ptr s,ptr pr,int frame,int substeps) bool {
   "One frame of substeps on the CPU, the same passes as the GPU station."
   def int n=load32(pr,4)
   def int mask=load32(pr,8)
   def int t=mask+1
   def f64 dt=load32_f32(pr,60),r=load32_f32(pr,124),g=load32_f32(pr,128)
   def f64 mus=load32_f32(pr,132),muk=load32_f32(pr,136),keep=load32_f32(pr,140)
   def f64 h=2.0*r,d2=4.0*r*r
   def ptr grid=malloc((t+n)*4)
   if !grid { return false }
   defer { free(grid) }
   for sub in range(substeps) {
      ;; Predict and clear.
      for c in range(t) { store32(grid,-1,c*4) }
      for i in range(n) {
         if float(frame)<_g(s,i,3) { _put(s,2*n+i,_g(s,i,0),_g(s,i,1),_g(s,i,2),0.0) continue }
         def f64 vy=_g(s,n+i,1)-g*dt
         store32_f32(s,vy,(n+i)*16+4)
         _put(s,2*n+i,_g(s,i,0)+_g(s,n+i,0)*dt,_g(s,i,1)+vy*dt,_g(s,i,2)+_g(s,n+i,2)*dt,1.0)
      }
      ;; Insert.
      for i in range(n) {
         if _g(s,2*n+i,3)<=0.0 { continue }
         def int hc=_hash(_cell(_g(s,2*n+i,0),h),_cell(_g(s,2*n+i,1),h),_cell(_g(s,2*n+i,2),h),mask)
         store32(grid,load32(grid,hc*4),(t+i)*4)
         store32(grid,i,hc*4)
      }
      ;; Solve P0 -> P1.
      for i in range(n) {
         def f64 px=_g(s,2*n+i,0),py=_g(s,2*n+i,1),pz=_g(s,2*n+i,2)
         if _g(s,2*n+i,3)<=0.0 { _put(s,3*n+i,px,py,pz,0.0) continue }
         def f64 xi=_g(s,i,0),yi=_g(s,i,1),zi=_g(s,i,2)
         def int cx=_cell(px,h),cy=_cell(py,h),cz=_cell(pz,h)
         mut f64 ox=0.0,oy=0.0,oz=0.0,cnt=0.0
         for dz in range(3) { for dy in range(3) { for dx in range(3) {
                  def int ax=cx+dx-1,ay=cy+dy-1,az=cz+dz-1
                  mut int j=load32(grid,_hash(ax,ay,az,mask)*4)
                  mut int k=0
                  while k<48 && j>=0 && j<n {
                     def int nj=load32(grid,(t+j)*4)
                     def f64 qx=_g(s,2*n+j,0),qy=_g(s,2*n+j,1),qz=_g(s,2*n+j,2)
                     if j!=i && _cell(qx,h)==ax && _cell(qy,h)==ay && _cell(qz,h)==az {
                        def f64 ex=px-qx,ey=py-qy,ez=pz-qz
                        def f64 l2=ex*ex+ey*ey+ez*ez
                        if l2<d2 && l2>1e-12 {
                           def f64 l=sqrt(l2)
                           def f64 nx=ex/l,ny=ey/l,nz=ez/l,ov=2.0*r-l
                           ox+=0.5*ov*nx oy+=0.5*ov*ny oz+=0.5*ov*nz
                           def f64 mx=(px-xi)-(qx-_g(s,j,0)),my=(py-yi)-(qy-_g(s,j,1)),mz=(pz-zi)-(qz-_g(s,j,2))
                           def f64 dn=mx*nx+my*ny+mz*nz
                           def f64 tx=mx-dn*nx,ty=my-dn*ny,tz=mz-dn*nz
                           def f64 lt=sqrt(tx*tx+ty*ty+tz*tz)
                           if lt>1e-9 {
                              mut f64 kk=0.5
                              if lt>=mus*ov { kk=0.5*muk*ov/lt if kk>0.5 { kk=0.5 } }
                              ox-=tx*kk oy-=ty*kk oz-=tz*kk
                           }
                           cnt+=1.0
                        }
                     }
                     j=nj k+=1
                  }
               } } }
         mut f64 sc=0.0
         if cnt>0.0 { sc=1.6/cnt if sc>1.0 { sc=1.0 } }
         def list q=_statics(pr,[px+ox*sc,py+oy*sc,pz+oz*sc],[xi,yi,zi])
         _put(s,3*n+i,float(q[0]),float(q[1]),float(q[2]),1.0)
      }
      ;; Finalize.
      for i in range(n) {
         if _g(s,3*n+i,3)<=0.0 { continue }
         def f64 px=_g(s,3*n+i,0),py=_g(s,3*n+i,1),pz=_g(s,3*n+i,2)
         mut f64 vx=(px-_g(s,i,0))/dt*keep,vy=(py-_g(s,i,1))/dt*keep,vz=(pz-_g(s,i,2))/dt*keep
         def f64 sp=sqrt(vx*vx+vy*vy+vz*vz)
         if sp>8.0 { vx*=8.0/sp vy*=8.0/sp vz*=8.0/sp }
         ;; Creep below 0.1 m/s fades quadratically, so heaps come to rest.
         if sp<0.1 { vx*=sp*10.0 vy*=sp*10.0 vz*=sp*10.0 }
         _put(s,i,px,py,pz,_g(s,i,3))
         _put(s,n+i,vx,vy,vz,0.0)
      }
   }
   true
}

fn stats(ptr s,int n,f64 cx,f64 cz) list {
   "[live, max speed, min y, max y, max horizontal radius from (cx, cz)] over live grains."
   mut int live=0
   mut f64 vmax=0.0,ylo=1e9,yhi=-1e9,rmax=0.0
   for i in range(n) {
      live+=1
      def f64 vx=_g(s,n+i,0),vy=_g(s,n+i,1),vz=_g(s,n+i,2)
      def f64 sp=sqrt(vx*vx+vy*vy+vz*vz)
      if sp>vmax { vmax=sp }
      def f64 y=_g(s,i,1)
      if y<ylo { ylo=y } if y>yhi { yhi=y }
      def f64 dx=_g(s,i,0)-cx,dz=_g(s,i,2)-cz
      def f64 rr=sqrt(dx*dx+dz*dz)
      if rr>rmax { rmax=rr }
   }
   [live,vmax,ylo,yhi,rmax]
}
