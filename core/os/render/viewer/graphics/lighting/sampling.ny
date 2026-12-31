;; Emissive triangle distribution for the progressive diffuse renderer.
;; Records are in ascending BVH face order; their CDF is weighted by area
;; and emitted luminance. All sampling and PDF queries use owned raw memory.
module core.os.render.viewer.graphics.lighting.sampling(owner,create,release,emitter_count,find_face,emission,solid_pdf,solid_pdf_at,choose_at,selection_probability,sample)
use core
use core.math (sqrt)
use core.math.physics.bvh as tri
use core.os.render.viewer.graphics.trace.rays as rays
use core.os.render.viewer.graphics.lighting.tree as hierarchy
use core.os.render.viewer.graphics.lighting.guiding as guiding

def int stride=8
def int header=3
def f64 pi=3.141592653589793

fn owner(int albedo,int material) int {
   ;; The flat BVH stores the owner as an exact f64 integer. Keep the low
   ;; 24 bits compatible with its existing RGB users and cap the high word.
   (albedo&0xffffff) | ((material>=0 && material<0x1ffffffe ? material+1 : 0)<<24)
}

fn _emitter(list materials,int id) list {
   def material=(id>>24)-1
   if material<0 || material>=materials.len { return [] }
   materials[material]
}

fn _area(ptr tree,int a) f64 {
   def ux=tri.read_f(tree,a+3)-tri.read_f(tree,a)
   def uy=tri.read_f(tree,a+4)-tri.read_f(tree,a+1)
   def uz=tri.read_f(tree,a+5)-tri.read_f(tree,a+2)
   def vx=tri.read_f(tree,a+6)-tri.read_f(tree,a)
   def vy=tri.read_f(tree,a+7)-tri.read_f(tree,a+1)
   def vz=tri.read_f(tree,a+8)-tri.read_f(tree,a+2)
   def x=uy*vz-uz*vy def y=uz*vx-ux*vz def z=ux*vy-uy*vx
   0.5*sqrt(x*x+y*y+z*z)
}

fn _weight(list rgb) f64 {
   if rgb.len!=3 { return 0.0 }
   def r=float(rgb[0]) def g=float(rgb[1]) def b=float(rgb[2])
   if !(r>=0.0 && g>=0.0 && b>=0.0 && r<1e12 && g<1e12 && b<1e12) { return 0.0 }
   r*0.2126+g*0.7152+b*0.0722
}

fn emitter_count(ptr p) int { p ? int(tri.read_f(p,0)) : 0 }

fn create(ptr tree,list materials) ptr {
   if !tree || materials.len==0 { return 0 }
   mut int n=0
   for i in range(tri.face_count(tree)) {
      def a=tri.face(tree,i)
      if _weight(_emitter(materials,int(tri.read_f(tree,a+12))))>0.0 { n+=1 }
   }
   if n==0 { return 0 }
   def p=zalloc(8*(header+n*stride))
   if !p { return 0 }
   mut int j=0
   mut f64 total=0.0
   for i in range(tri.face_count(tree)) {
      def a=tri.face(tree,i)
      def rgb=_emitter(materials,int(tri.read_f(tree,a+12)))
      def weight=_weight(rgb)
      if weight<=0.0 { continue }
      def area=_area(tree,a)
      if !(area>0.0 && area<1e24) { continue }
      total+=area*weight
      def k=header+j*stride
      tri.write_f(p,k,float(a)) tri.write_f(p,k+1,area)
      tri.write_f(p,k+2,weight) tri.write_f(p,k+3,total)
      tri.write_f(p,k+4,float(rgb[0])) tri.write_f(p,k+5,float(rgb[1])) tri.write_f(p,k+6,float(rgb[2]))
      j+=1
   }
   if j==0 || !(total>0.0 && total<1e40) { free(p) return 0 }
   tri.write_f(p,0,float(j)) tri.write_f(p,1,total)
   store64(p,hierarchy.create(tree,p,j,header,stride),16)
   p
}

fn release(ptr p) { if p { hierarchy.release(load64(p,16)) free(p) } }

fn find_face(ptr p,int face) int {
   mut int lo=0
   mut int hi=emitter_count(p)
   while lo<hi {
      def mid=(lo+hi)/2
      def k=header+mid*stride
      def a=int(tri.read_f(p,k))
      if a==face { return k }
      if a<face { lo=mid+1 } else { hi=mid }
   }
   -1
}

fn _valid_record(ptr p,int k) bool {
   p && k>=header && k<header+stride*emitter_count(p) && (k-header)%stride==0
}

fn emission(ptr p,int k,int channel) f64 {
   _valid_record(p,k) && channel>=0 && channel<3 ? tri.read_f(p,k+4+channel) : 0.0
}

fn solid_pdf(ptr p,int k,f64 distance2,f64 cosine) f64 {
   ;; p_A = luminance / total_weight; Jacobian dA/domega = r²/cos.
   if !_valid_record(p,k) || !(distance2>0.0 && cosine>1e-12) { return 0.0 }
   tri.read_f(p,k+2)/tri.read_f(p,1)*distance2/cosine
}

fn _choose(ptr p,f64 u) int {
   mut int lo=0
   mut int hi=emitter_count(p)-1
   def target=tri.read_f(p,1)*u
   while lo<hi {
      def mid=(lo+hi)/2
      if target<tri.read_f(p,header+mid*stride+3) { hi=mid } else { lo=mid+1 }
   }
   header+lo*stride
}

fn choose_at(ptr p,f64 u,f64 x,f64 y,f64 z) int {
   if !p || emitter_count(p)==0 { return -1 }
   def h=load64(p,16)
   h ? hierarchy.choose(h,u,x,y,z) : _choose(p,u)
}

fn selection_probability(ptr p,int k,f64 x,f64 y,f64 z) f64 {
   if !_valid_record(p,k) { return 0.0 }
   def h=load64(p,16)
   h ? hierarchy.probability(h,int(tri.read_f(p,k+7)),x,y,z) : tri.read_f(p,k+1)*tri.read_f(p,k+2)/tri.read_f(p,1)
}

fn solid_pdf_at(ptr p,int k,f64 x,f64 y,f64 z,f64 distance2,f64 cosine) f64 {
   if !_valid_record(p,k) || !(distance2>0.0 && cosine>1e-12) { return 0.0 }
   selection_probability(p,k,x,y,z)/tri.read_f(p,k+1)*distance2/cosine
}

fn sample(ptr p,ptr tree,ptr out,f64 x,f64 y,f64 z,f64 nx,f64 ny,f64 nz,
   f64 choose,f64 u,f64 v,bool competing,bool spatial=true,ptr direction_cell=0,ptr proxy=0) bool {
   ;; Sample a point uniformly on the selected triangle. Use the same
   ;; solid-angle measure for both techniques and the balance heuristic.
   ;; The outgoing value is irradiance times a unit Lambertian BRDF.
   if !p || emitter_count(p)==0 { return false }
   def k=spatial ? choose_at(p,choose,x,y,z) : _choose(p,choose)
   def a=int(tri.read_f(p,k))
   def root=sqrt(u)
   def w0=1.0-root def w1=root*(1.0-v) def w2=root*v
   def sx=tri.read_f(tree,a)*w0+tri.read_f(tree,a+3)*w1+tri.read_f(tree,a+6)*w2-x
   def sy=tri.read_f(tree,a+1)*w0+tri.read_f(tree,a+4)*w1+tri.read_f(tree,a+7)*w2-y
   def sz=tri.read_f(tree,a+2)*w0+tri.read_f(tree,a+5)*w1+tri.read_f(tree,a+8)*w2-z
   def distance2=sx*sx+sy*sy+sz*sz
   if !(distance2>1e-12) { return false }
   def distance=sqrt(distance2)
   def dx=sx/distance def dy=sy/distance def dz=sz/distance
   def receiver=nx*dx+ny*dy+nz*dz
   ;; The diagnostic renderer treats triangle surfaces as double sided.
   def emitter=abs(tri.read_f(tree,a+9)*dx+tri.read_f(tree,a+10)*dy+tri.read_f(tree,a+11)*dz)
   if receiver<=0.0 || emitter<=1e-12 { return false }
   def pdf=spatial ? solid_pdf_at(p,k,x,y,z,distance2,emitter) : solid_pdf(p,k,distance2,emitter)
   if !(pdf>0.0) || rays.hit(out,tree,x,y,z,dx,dy,dz,distance-1e-6,true,-1,proxy) { return false }
   def brdf=receiver/pi
   def bsdf_pdf=direction_cell ? guiding.pdf(direction_cell,nx,ny,nz,dx,dy,dz) : brdf
   def scale=brdf/(pdf+(competing ? bsdf_pdf : 0.0))
   tri.write_f(out,0,emission(p,k,0)*scale)
   tri.write_f(out,1,emission(p,k,1)*scale)
   tri.write_f(out,2,emission(p,k,2)*scale)
   true
}
