;; Capsule test dummies, after NaturalMotion's euphoria demo figures: every
;; body part a smooth lit capsule or sphere in one matte plastic, so the
;; pose and the physics read at a glance and nothing looks like a crate.
;; The head is one lofted shell taken from the ALS ragdoll's head mesh.
;; Draws into the solid batch (solid.vertex_material, paint kind 5) with
;; per-vertex normals; no lists are built per vertex.
module core.os.render.viewer.engine.world.dummy(capsule,taper,taper_xyz,sphere,head)
use core
use core.os.render as gfx
use core.math (sqrt,sin,cos,abs)
use core.os.render.viewer.engine.world.solid as solid
use core.math.physics.bvh (low,high)

def f64 ROUGH=0.42
def f64 TAU=6.283185307179586

;; Sides and cap rows by thickness (metres): the trunk, neck, upper limbs
;; and feet 16 and 3, forearms, palms and toe caps 12 and 3, fingers and
;; eyes 8 and 2.
def f64 BIG=0.05
def f64 MID=0.015

;; Ring trig for 8, 12 and 16 sides: cos/sin pairs in that order.
mut ?ptr _trig=0

;; One capsule's vertex grid: up to 10 rows of 16, xyz and normal.
mut ?ptr _dm_verts=0

fn _trig_table() ?ptr {
   if _trig { return _trig }
   def ?ptr t=malloc(36*16)
   if !t { return 0 }
   for i in range(36) {
      def int n=i<8 ? 8 : (i<20 ? 12 : 16)
      def int k=i<8 ? i : (i<20 ? i-8 : i-20)
      def f64 a=TAU*float(k)/float(n)
      store64_f64(t,cos(a),i*16)
      store64_f64(t,sin(a),i*16+8)
   }
   _trig=t
   t
}

fn capsule(list a,list b,f64 r,list tint) {
   "A smooth lit capsule of radius r between points a and b."
   taper(a,b,r,r,tint)
}

fn taper(list a,list b,f64 ra,f64 rb,list tint) {
   "A smooth lit tapered capsule: radius ra at a, rb at b (a limb, a waist)."
   taper_xyz(float(a[0]),float(a[1]),float(a[2]),float(b[0]),float(b[1]),float(b[2]),ra,rb,tint)
}

fn taper_xyz(f64 ax,f64 ay,f64 az,f64 bx,f64 by,f64 bz,f64 ra,f64 rb,list tint) {
   "taper with the end points as numbers: no lists for a caller that has them."
   mut f64 dx=bx-ax,dy=by-ay,dz=bz-az
   def f64 radius=high(ra,rb)
   if !gfx.world_box_visible((ax+bx)*0.5,(ay+by)*0.5,(az+bz)*0.5,
      abs(dx)*0.5+radius,abs(dy)*0.5+radius,abs(dz)*0.5+radius) { return }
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
   ;; The cone between the two spheres touches each along the latitude
   ;; whose sine is this slope; there the side normal leans that far.
   def f64 tilt=len>1e-6 ? low(0.9,high(-0.9,(ra-rb)/len)) : 0.0
   def f64 ctilt=sqrt(1.0-tilt*tilt)
   if !_dm_verts { _dm_verts=malloc(10*16*48) }
   def ?ptr buf=_dm_verts
   def ?ptr trig=_trig_table()
   if !buf || !trig { return }
   def f64 rmax=high(ra,rb)
   def int n=rmax>=BIG ? 16 : (rmax>=MID ? 12 : 8)
   def int h=n==8 ? 2 : 3
   def int t0=n==16 ? 20 : (n==12 ? 8 : 0)
   def int rows=2*h+2
   ;; Rows 0..h run from the a pole to the a tangent ring, h+1..2h+1 from
   ;; the b tangent ring to the b pole.
   mut int row=0
   while row<rows {
      def bool at_a=row<=h
      def int k=at_a ? row : row-h-1
      def f64 r=at_a ? ra : rb
      def f64 t=at_a ? TAU*(-0.25+0.25*float(k)/float(h)) : TAU*0.25*float(k)/float(h)
      mut f64 s=sin(t),c=cos(t)
      if (at_a && k==h) || (!at_a && k==0) { s=tilt c=ctilt }
      def f64 ox=at_a ? ax : bx,oy=at_a ? ay : by,oz=at_a ? az : bz
      def f64 dsx=dx*s,dsy=dy*s,dsz=dz*s
      mut int j=0
      while j<n {
         def f64 ct=load64_f64(trig,(t0+j)*16),st=load64_f64(trig,(t0+j)*16+8)
         def f64 rx=ux*ct+vx*st,ry=uy*ct+vy*st,rz=uz*ct+vz*st
         def f64 nx=rx*c+dsx,ny=ry*c+dsy,nz=rz*c+dsz
         def int off=(row*n+j)*48
         store64_f64(buf,ox+nx*r,off)
         store64_f64(buf,oy+ny*r,off+8)
         store64_f64(buf,oz+nz*r,off+16)
         store64_f64(buf,nx,off+24)
         store64_f64(buf,ny,off+32)
         store64_f64(buf,nz,off+40)
         j+=1
      }
      row+=1
   }
   ;; A sphere's two tangent rings coincide: leave out the empty band.
   solid.grid_material(buf,rows,n,len<=1e-6 ? h : -1,color,5,ROUGH)
}

fn sphere(list p,f64 r,list tint) {
   "A smooth lit sphere: a capsule of zero length."
   capsule(p,p,r,tint)
}

;; ------------------------------------------------------------------ head
;; Horizontal sections of the ALS ragdoll's head mesh, in its centimetres:
;; height over the shoulder line, then the hull radius from the skull axis
;; every 10 degrees from the nose (0) round the side (90) to the nape (180);
;; the head is mirror symmetric. Taken from the mesh (convex hull of each
;; plane section, Catmull-Rom to 10 degrees, smoothed over three rows), then
;; the jaw squared a little wider and the chin pulled in, the nape tucked
;; onto the neck. The rows run chin to crown.
fn _head_sections() list {
   [[9.30,9.91,9.42,8.41,7.07,6.39,6.04,5.90,5.86,5.89,6.03,6.26,6.73,7.35,7.96,8.49,8.90,9.30,9.56,9.65],
      [10.50,10.36,10.14,9.41,8.19,7.30,6.74,6.46,6.31,6.25,6.29,6.42,6.83,7.43,8.03,8.59,9.06,9.48,9.75,9.86],
      [11.90,10.78,10.61,10.10,9.18,8.27,7.57,7.10,6.81,6.62,6.56,6.61,6.94,7.49,8.07,8.62,9.11,9.52,9.79,9.91],
      [13.50,11.13,10.89,10.50,9.90,9.18,8.50,7.86,7.40,7.05,6.83,6.81,7.03,7.48,7.99,8.50,8.96,9.33,9.58,9.70],
      [15.10,11.67,11.24,10.80,10.36,9.74,9.11,8.46,7.91,7.45,7.13,7.00,7.11,7.44,7.90,8.36,8.76,9.06,9.26,9.35],
      [16.70,12.08,11.50,10.99,10.67,10.06,9.45,8.88,8.41,8.01,7.72,7.57,7.61,7.84,8.24,8.65,9.00,9.23,9.38,9.44],
      [18.30,12.21,11.55,11.00,10.72,10.17,9.60,9.08,8.72,8.46,8.31,8.25,8.33,8.54,8.88,9.26,9.63,9.89,10.04,10.09],
      [19.90,12.04,11.36,10.77,10.50,10.12,9.66,9.17,8.86,8.70,8.65,8.71,8.86,9.11,9.44,9.83,10.23,10.54,10.73,10.80],
      [21.50,11.67,11.13,10.65,10.42,10.11,9.72,9.30,9.03,8.89,8.88,8.96,9.15,9.43,9.81,10.23,10.65,10.98,11.20,11.27],
      [23.10,11.47,11.23,10.95,10.66,10.18,9.70,9.30,9.06,8.93,8.93,9.03,9.25,9.56,9.99,10.46,10.91,11.25,11.46,11.53],
      [24.70,11.37,11.38,11.20,10.78,10.16,9.61,9.22,8.99,8.86,8.84,8.98,9.23,9.58,10.04,10.52,10.98,11.32,11.52,11.56],
      [26.30,11.17,11.21,11.00,10.52,9.93,9.43,9.07,8.84,8.70,8.66,8.83,9.11,9.49,9.95,10.42,10.87,11.18,11.34,11.36],
      [27.90,10.80,10.77,10.51,10.05,9.56,9.12,8.79,8.56,8.41,8.35,8.53,8.83,9.22,9.67,10.12,10.53,10.80,10.92,10.91],
      [29.50,10.17,10.11,9.85,9.42,8.96,8.55,8.23,8.02,7.87,7.82,7.99,8.27,8.63,9.06,9.49,9.87,10.10,10.20,10.19],
      [31.10,9.16,9.11,8.86,8.46,8.02,7.64,7.34,7.13,7.01,6.99,7.12,7.36,7.68,8.08,8.48,8.84,9.05,9.15,9.14],
      [32.50,7.70,7.64,7.42,7.06,6.70,6.36,6.08,5.89,5.79,5.79,5.89,6.08,6.37,6.74,7.11,7.42,7.65,7.75,7.75],
      [33.70,5.65,5.59,5.42,5.16,4.91,4.66,4.44,4.30,4.25,4.27,4.34,4.48,4.70,5.01,5.31,5.57,5.79,5.93,5.96],
      [34.60,3.08,2.98,2.89,2.85,2.74,2.61,2.50,2.45,2.47,2.54,2.57,2.65,2.78,2.97,3.15,3.32,3.52,3.71,3.84]]
}

;; 36 sides; rows: a pole in the neck, the neck ring, three rings closing
;; under the jaw, the 18 sections (the top one widened into a crown ring),
;; one ring over it and the crown pole.
def int HN=36
def int HR=25

;; The neck the head sits on, in the head's plane: centre behind the skull
;; axis and radius (cm). The underside of the jaw rises this far toward the
;; ears, falling off over the lowest 3.4 cm.
def f64 NECK_C= -3.5
def f64 NECK_R=5.8
def f64 LIFT=3.2

;; The head grid in its own frame (x forward, y up, z lateral; cm), built
;; once, and its world copy for the frame being drawn.
mut ?ptr _hd_local=0
mut ?ptr _hd_world=0

fn _neck_r(f64 a) f64 {
   "Distance from the skull axis to the neck circle in direction a."
   def f64 sa=sin(a)
   NECK_C*cos(a)+sqrt(NECK_R*NECK_R-NECK_C*NECK_C*sa*sa)
}

fn _head_point(list tab,int i,int k,f64 a) list {
   "[x,y,z] of head row i in direction a (section column k)."
   def f64 y0=float(tab[0][0])
   if i==0 { return [NECK_C,y0-3.9,0.0] }
   if i==HR-1 { return [-0.3,float(tab[17][0])+0.5,0.0] }
   mut f64 r=0.0,y=0.0
   if i<=4 {
      ;; Blend the chin row into the neck circle.
      def f64 w=i==1 ? 0.0 : (i==2 ? 0.22 : (i==3 ? 0.55 : 0.84))
      def f64 dy=i==1 ? 3.1 : (i==2 ? 2.2 : (i==3 ? 1.35 : 0.6))
      r=w*float(tab[0][1+k])+(1.0-w)*_neck_r(a)
      y=y0-dy
   } elif i<=22 {
      def row=tab[i-5]
      r=float(row[1+k]) y=float(row[0])
      if i==22 { r=r*1.12 y=y-0.15 }
   } else {
      r=float(tab[17][1+k])*0.62 y=float(tab[17][0])+0.3
   }
   def f64 sa=sin(a)
   y=y+LIFT*low(1.25,high(0.0,(y0+3.4-y)/3.4))*sa*sa
   [r*cos(a),y,r*sa]
}

fn _head_build() ?ptr {
   if _hd_local { return _hd_local }
   def ?ptr buf=malloc(HR*HN*48)
   if !buf { return 0 }
   def tab=_head_sections()
   for i in range(HR) {
      for j in range(HN) {
         def int k=j<=HN/2 ? j : HN-j
         def p=_head_point(tab,i,k,TAU*float(j)/float(HN))
         def int off=(i*HN+j)*48
         store64_f64(buf,float(p[0]),off)
         store64_f64(buf,float(p[1]),off+8)
         store64_f64(buf,float(p[2]),off+16)
      }
   }
   ;; Normals across the grid: up the rows crossed with round the ring.
   for i in range(HR) {
      for j in range(HN) {
         mut f64 nx=0.0,ny=i==0 ? -1.0 : 1.0,nz=0.0
         if i>0 && i<HR-1 {
            def int jp=(i*HN+(j+1)%HN)*48,jm=(i*HN+(j+HN-1)%HN)*48
            def int ip=((i+1)*HN+j)*48,im=((i-1)*HN+j)*48
            def f64 tx=load64_f64(buf,jp)-load64_f64(buf,jm),ty=load64_f64(buf,jp+8)-load64_f64(buf,jm+8)
            def f64 tz=load64_f64(buf,jp+16)-load64_f64(buf,jm+16)
            def f64 vx=load64_f64(buf,ip)-load64_f64(buf,im),vy=load64_f64(buf,ip+8)-load64_f64(buf,im+8)
            def f64 vz=load64_f64(buf,ip+16)-load64_f64(buf,im+16)
            nx=vy*tz-vz*ty ny=vz*tx-vx*tz nz=vx*ty-vy*tx
            def f64 l=sqrt(nx*nx+ny*ny+nz*nz)
            if l>1e-12 { nx=nx/l ny=ny/l nz=nz/l }
         }
         def int off=(i*HN+j)*48
         store64_f64(buf,nx,off+24)
         store64_f64(buf,ny,off+32)
         store64_f64(buf,nz,off+40)
      }
   }
   _hd_local=buf
   buf
}

fn head(list o,list f,list u,list l,f64 s,list tint) {
   "The lofted head: a point (x,y,z) of its grid in cm sits at o+f*x*s+u*y*s+l*z*s; y runs up from the shoulder line, x forward."
   ;; The loft and neck lie within 50 cm of the shoulder origin.
   def f64 radius=50.0*abs(s)
   if !gfx.world_box_visible(float(o[0]),float(o[1]),float(o[2]),radius,radius,radius) { return }
   def ?ptr src=_head_build()
   if !_hd_world { _hd_world=malloc(HR*HN*48) }
   def ?ptr dst=_hd_world
   if !src || !dst { return }
   def f64 ox=float(o[0]),oy=float(o[1]),oz=float(o[2])
   def f64 fx=float(f[0]),fy=float(f[1]),fz=float(f[2])
   def f64 ux=float(u[0]),uy=float(u[1]),uz=float(u[2])
   def f64 lx=float(l[0]),ly=float(l[1]),lz=float(l[2])
   mut int v=0
   while v<HR*HN {
      def int off=v*48
      def f64 x=load64_f64(src,off)*s,y=load64_f64(src,off+8)*s,z=load64_f64(src,off+16)*s
      def f64 a=load64_f64(src,off+24),b=load64_f64(src,off+32),c=load64_f64(src,off+40)
      mut f64 nx=fx*a+ux*b+lx*c,ny=fy*a+uy*b+ly*c,nz=fz*a+uz*b+lz*c
      def f64 nl=sqrt(nx*nx+ny*ny+nz*nz)
      if nl>1e-12 { nx=nx/nl ny=ny/nl nz=nz/nl }
      store64_f64(dst,ox+fx*x+ux*y+lx*z,off)
      store64_f64(dst,oy+fy*x+uy*y+ly*z,off+8)
      store64_f64(dst,oz+fz*x+uz*y+lz*z,off+16)
      store64_f64(dst,nx,off+24)
      store64_f64(dst,ny,off+32)
      store64_f64(dst,nz,off+40)
      v+=1
   }
   solid.grid_material(dst,HR,HN,0,solid.pack(tint),5,ROUGH)
}
