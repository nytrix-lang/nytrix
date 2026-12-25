;; Capsule test dummies, after NaturalMotion's euphoria demo figures: every
;; body part a smooth lit capsule or sphere in one matte plastic, so the
;; pose and the physics read at a glance and nothing looks like a crate.
;; Draws into the solid batch (solid.vertex_material, paint kind 5) with
;; per-vertex normals; no lists are built per vertex.
module core.os.render.viewer.engine.world.dummy(capsule,taper,sphere)
use core
use core.math (sqrt,sin,cos,abs)
use core.os.render.viewer.engine.world.solid as solid
use core.math.physics.bvh (low,high)

def int SEG=10
def f64 ROUGH=0.42

;; Latitude rows of a capsule, from the a pole through the cylinder to the
;; b pole: sin/cos of -90,-60,-30,0 on the a cap and 0,30,60,90 on the b cap.
def f64 S30=0.5
def f64 C30=0.8660254037844386

fn _row(int i) f64 {
   "Axial sine of capsule row i (0..7)."
   if i==0 { return -1.0 }
   if i==1 { return -C30 }
   if i==2 { return -S30 }
   if i==5 { return S30 }
   if i==6 { return C30 }
   if i==7 { return 1.0 }
   0.0
}

fn _ring(int i) f64 {
   "Radial cosine of capsule row i."
   if i==0 || i==7 { return 0.0 }
   if i==1 || i==6 { return S30 }
   if i==2 || i==5 { return C30 }
   1.0
}

fn _ct(int s) f64 {
   def int k=s%SEG
   if k==0 { return 1.0 }
   if k==1 || k==9 { return 0.8090169943749475 }
   if k==2 || k==8 { return 0.30901699437494745 }
   if k==3 || k==7 { return -0.30901699437494734 }
   if k==4 || k==6 { return -0.8090169943749473 }
   -1.0
}

fn _st(int s) f64 {
   def int k=s%SEG
   if k==0 || k==5 { return 0.0 }
   if k==1 || k==4 { return 0.5877852522924731 }
   if k==2 || k==3 { return 0.9510565162951535 }
   if k==6 || k==9 { return -0.5877852522924731 }
   -0.9510565162951535
}

fn _emit(f64 ax,f64 ay,f64 az,f64 bx,f64 by,f64 bz,f64 dx,f64 dy,f64 dz,
   f64 ux,f64 uy,f64 uz,f64 vx,f64 vy,f64 vz,f64 ra,f64 rb,f64 tilt,int row,int seg,int color) {
   ;; Rows 0..3 sit on the a end (radius ra), 4..7 on the b end (rb). On a
   ;; taper the side normal leans toward the thin end by `tilt`.
   def f64 r=row<4 ? ra : rb
   def f64 s0=_row(row),c=_ring(row)
   def f64 s=row==3 || row==4 ? tilt : s0
   def f64 ct=_ct(seg),st=_st(seg)
   def f64 rx=ux*ct+vx*st,ry=uy*ct+vy*st,rz=uz*ct+vz*st
   def f64 nx=rx*c+dx*s,ny=ry*c+dy*s,nz=rz*c+dz*s
   def f64 ox=row<4 ? ax : bx,oy=row<4 ? ay : by,oz=row<4 ? az : bz
   solid.vertex_material(ox+nx*r,oy+ny*r,oz+nz*r,nx,ny,nz,color,5,ROUGH)
}

fn capsule(list a,list b,f64 r,list tint) {
   "A smooth lit capsule of radius r between points a and b."
   taper(a,b,r,r,tint)
}

fn taper(list a,list b,f64 ra,f64 rb,list tint) {
   "A smooth lit tapered capsule: radius ra at a, rb at b (a limb, a waist)."
   def f64 ax=float(a[0]),ay=float(a[1]),az=float(a[2])
   def f64 bx=float(b[0]),by=float(b[1]),bz=float(b[2])
   mut f64 dx=bx-ax,dy=by-ay,dz=bz-az
   def f64 len=sqrt(dx*dx+dy*dy+dz*dz)
   if len>1e-6 { dx=dx/len dy=dy/len dz=dz/len } else { dx=0.0 dy=1.0 dz=0.0 }
   ;; Any unit vector off the axis, then two perpendiculars.
   mut f64 sx=0.0,sy=1.0,sz=0.0
   if abs(dy)>0.9 { sx=1.0 sy=0.0 }
   mut f64 ux=sy*dz-sz*dy,uy=sz*dx-sx*dz,uz=sx*dy-sy*dx
   def f64 ul=sqrt(ux*ux+uy*uy+uz*uz)
   ux=ux/ul uy=uy/ul uz=uz/ul
   def f64 vx=dy*uz-dz*uy,vy=dz*ux-dx*uz,vz=dx*uy-dy*ux
   def int color=solid.pack(tint)
   ;; Side slope of the cone between the two spheres.
   def f64 tilt=len>1e-6 ? low(0.9,high(-0.9,(ra-rb)/len)) : 0.0
   mut int row=0
   while row<7 {
      mut int k=0
      while k<SEG {
         ;; Two triangles per band segment, wound outward.
         _emit(ax,ay,az,bx,by,bz,dx,dy,dz,ux,uy,uz,vx,vy,vz,ra,rb,tilt,row,k,color)
         _emit(ax,ay,az,bx,by,bz,dx,dy,dz,ux,uy,uz,vx,vy,vz,ra,rb,tilt,row+1,k,color)
         _emit(ax,ay,az,bx,by,bz,dx,dy,dz,ux,uy,uz,vx,vy,vz,ra,rb,tilt,row+1,k+1,color)
         _emit(ax,ay,az,bx,by,bz,dx,dy,dz,ux,uy,uz,vx,vy,vz,ra,rb,tilt,row,k,color)
         _emit(ax,ay,az,bx,by,bz,dx,dy,dz,ux,uy,uz,vx,vy,vz,ra,rb,tilt,row+1,k+1,color)
         _emit(ax,ay,az,bx,by,bz,dx,dy,dz,ux,uy,uz,vx,vy,vz,ra,rb,tilt,row,k+1,color)
         k+=1
      }
      row+=1
   }
}

fn sphere(list p,f64 r,list tint) {
   "A smooth lit sphere: a capsule of zero length."
   capsule(p,p,r,tint)
}
