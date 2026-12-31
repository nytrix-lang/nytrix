;; Procedural wooden ladder, after "Low-Poly Ladder" by Emma-Lie Kamping
;; (CC-BY-4.0; the reference stays in tmp/models): two hexagonal stiles and
;; flattened rungs let into them, flat shaded. Local frame: rungs along X,
;; up along Y, the climbing face toward +Z, the foot at y=0.
module core.os.render.viewer.graphics.geometry.ladder(mesh)
use core
use core.math (sin,cos,sqrt)

;; One flat-shaded prism along a vertical or horizontal axis. `ring` holds
;; the cross-section corners as [u,v] pairs around the axis; `a` and `b`
;; are the two end centres and `uaxis`/`vaxis` the cross-section axes.
;; `tip` scales the ring at `b`, so a tip under 1 makes a chamfer frustum
;; that shares its base ring with the prism below (no step, no gap).
fn _prism(dict g,list a,list b,list uaxis,list vaxis,list ring,bool caps,f64 tip=1.0) {
   def int n=ring.len
   def f64 dx=float(b[0])-float(a[0]),dy=float(b[1])-float(a[1]),dz=float(b[2])-float(a[2])
   def f64 dl=sqrt(dx*dx+dy*dy+dz*dz)
   def ax=[dx/dl,dy/dl,dz/dl]
   for i in range(n) {
      def p=ring[i],q=ring[(i+1)%n]
      mut list corners=[]
      for e in [0,1] {
         def end=e==0 ? a : b
         def f64 k=e==0 ? 1.0 : tip
         for c in [p,q] {
            def f64 cu=k*float(c[0]),cv=k*float(c[1])
            corners=corners.append([float(end[0])+float(uaxis[0])*cu+float(vaxis[0])*cv,
                  float(end[1])+float(uaxis[1])*cu+float(vaxis[1])*cv,
                  float(end[2])+float(uaxis[2])*cu+float(vaxis[2])*cv])
         }
      }
      ;; Face normal: the face plane's own normal, turned away from the axis
      ;; (radial for a prism, tilted toward `b` for a chamfer).
      def f64 mu=0.5*(float(p[0])+float(q[0])),mv=0.5*(float(p[1])+float(q[1]))
      def f64 rx=float(uaxis[0])*mu+float(vaxis[0])*mv,ry=float(uaxis[1])*mu+float(vaxis[1])*mv,rz=float(uaxis[2])*mu+float(vaxis[2])*mv
      def c0=corners[0],c1=corners[1],c2=corners[2]
      def f64 ex=float(c1[0])-float(c0[0]),ey=float(c1[1])-float(c0[1]),ez=float(c1[2])-float(c0[2])
      def f64 fx=float(c2[0])-float(c0[0]),fy=float(c2[1])-float(c0[1]),fz=float(c2[2])-float(c0[2])
      mut f64 nx=ey*fz-ez*fy,ny=ez*fx-ex*fz,nz=ex*fy-ey*fx
      if nx*rx+ny*ry+nz*rz<0.0 { nx=-nx ny=-ny nz=-nz }
      def f64 nl=sqrt(nx*nx+ny*ny+nz*nz)
      if nl>1e-12 { nx/=nl ny/=nl nz/=nl }
      _quad(g,corners[0],corners[1],corners[3],corners[2],[nx,ny,nz])
   }
   if caps {
      for k in [0,1] {
         def end=k==0 ? a : b
         def f64 s=k==0 ? -1.0 : 1.0
         def f64 m=k==0 ? 1.0 : tip
         def int base=g["p"].len/3
         for c in ring {
            def f64 cu=m*float(c[0]),cv=m*float(c[1])
            _vertex(g,[float(end[0])+float(uaxis[0])*cu+float(vaxis[0])*cv,
                  float(end[1])+float(uaxis[1])*cu+float(vaxis[1])*cv,
                  float(end[2])+float(uaxis[2])*cu+float(vaxis[2])*cv],
               [float(ax[0])*s,float(ax[1])*s,float(ax[2])*s])
         }
         for i in range(1,n-1) {
            if k==0 { g["i"]=g["i"].append(base).append(base+i+1).append(base+i) }
            else { g["i"]=g["i"].append(base).append(base+i).append(base+i+1) }
         }
      }
   }
}

;; A flat end cap of `ring` scaled by m at `end`, facing ny*Y (stiles stand
;; along Y).
fn _cap(dict g,list end,list uaxis,list vaxis,list ring,f64 m,f64 ny) {
   def int base=g["p"].len/3
   def int n=ring.len
   for c in ring {
      def f64 cu=m*float(c[0]),cv=m*float(c[1])
      _vertex(g,[float(end[0])+float(uaxis[0])*cu+float(vaxis[0])*cv,
            float(end[1])+float(uaxis[1])*cu+float(vaxis[1])*cv,
            float(end[2])+float(uaxis[2])*cu+float(vaxis[2])*cv],[0.0,ny,0.0])
   }
   for i in range(1,n-1) {
      ;; The ring runs counter-clockwise in (x,z), which faces -Y.
      if ny<0.0 { g["i"]=g["i"].append(base).append(base+i).append(base+i+1) }
      else { g["i"]=g["i"].append(base).append(base+i+1).append(base+i) }
   }
}

fn _vertex(dict g,list p,list n) {
   g["p"]=g["p"].append(float(p[0])).append(float(p[1])).append(float(p[2]))
   g["n"]=g["n"].append(float(n[0])).append(float(n[1])).append(float(n[2]))
}

;; Wound so the face looks along `n`; two triangles.
fn _quad(dict g,list a,list b,list c,list d,list n) {
   def int base=g["p"].len/3
   for p in [a,b,c,d] { _vertex(g,p,n) }
   ;; Flip the winding when it disagrees with the wanted normal.
   def f64 ux=float(b[0])-float(a[0]),uy=float(b[1])-float(a[1]),uz=float(b[2])-float(a[2])
   def f64 vx=float(c[0])-float(a[0]),vy=float(c[1])-float(a[1]),vz=float(c[2])-float(a[2])
   def f64 cx=uy*vz-uz*vy,cy=uz*vx-ux*vz,cz=ux*vy-uy*vx
   if cx*float(n[0])+cy*float(n[1])+cz*float(n[2])>=0.0 {
      g["i"]=g["i"].append(base).append(base+1).append(base+2).append(base).append(base+2).append(base+3)
   } else {
      g["i"]=g["i"].append(base).append(base+2).append(base+1).append(base).append(base+3).append(base+2)
   }
}

;; A small repeatable wobble per rung, so the wood is not machine-perfect.
fn _jitter(int k,int salt) f64 {
   def int h=((k*73856093)^(salt*19349663))&0xffff
   float(h)/65535.0-0.5
}

fn mesh(f64 height,f64 width=0.48,f64 pitch=0.3,f64 first=0.4) dict {
   "Ladder geometry {positions,normals,indices}: stiles `width` apart (centres), rungs every `pitch` from `first`."
   def dict g={"p":[],"n":[],"i":[]}
   ;; Stiles: hexagons 3.4 cm across the flats, a flat facing the climber,
   ;; chamfered top caps.
   def f64 rr=0.034
   mut list hex=[]
   for i in range(6) {
      def f64 t=(float(i)+0.5)*1.0471975512
      hex=hex.append([rr*cos(t),rr*sin(t)])
   }
   for side in [-1.0,1.0] {
      def f64 x=side*0.5*width
      ;; The shaft is open at the top: a 2 cm chamfer continues from its
      ;; rim into a 70% hexagon cap, one closed surface with no step.
      _prism(g,[x,0.0,0.0],[x,height-0.02,0.0],[1.0,0.0,0.0],[0.0,0.0,1.0],hex,false)
      _prism(g,[x,height-0.02,0.0],[x,height,0.0],[1.0,0.0,0.0],[0.0,0.0,1.0],hex,false,0.7)
      _cap(g,[x,0.0,0.0],[1.0,0.0,0.0],[0.0,0.0,1.0],hex,1.0,-1.0)
      _cap(g,[x,height,0.0],[1.0,0.0,0.0],[0.0,0.0,1.0],hex,0.7,1.0)
   }
   ;; Rungs: flattened octagons, 5.2 cm deep and 3.2 cm tall, let 1.2 cm
   ;; into each stile; each sits a few millimetres off true.
   mut f64 y=first
   mut int k=0
   while y<height-0.12 {
      def f64 tall=0.016+0.0015*_jitter(k,1),deep=0.026+0.002*_jitter(k,2)
      def f64 dy=0.004*_jitter(k,3)
      mut list oct=[]
      for i in range(8) {
         def f64 t=(float(i)+0.5)*0.785398163
         oct=oct.append([deep*cos(t)/0.9239,tall*sin(t)/0.9239])
      }
      def f64 half=0.5*width-rr+0.012
      _prism(g,[-half,y+dy,0.0],[half,y-dy,0.0],[0.0,0.0,1.0],[0.0,1.0,0.0],oct,false)
      y+=pitch
      k+=1
   }
   {"positions":g["p"],"normals":g["n"],"indices":g["i"]}
}
