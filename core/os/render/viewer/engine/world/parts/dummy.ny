;; Simple lit capsules for solid-batch drawing without indexed mesh support.
;; Draws into the solid batch (solid.vertex_material, paint kind 5) with
;; per-vertex normals; no lists are built per vertex.
module core.os.render.viewer.engine.world.parts.dummy(capsule,taper,taper_xyz,sphere)
use core
use core.os.render as gfx
use core.math (sqrt,sin,cos,abs)
use core.os.render.viewer.engine.world.parts.solid as solid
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
