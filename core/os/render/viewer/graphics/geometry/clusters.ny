;; Flatten meshopt hierarchy records once. A cut emits a child exactly when
;; its parent error exceeds the pixel budget and its own error fits.
module core.os.render.viewer.graphics.geometry.clusters(create,release,put,pack,select_cut,reset_cut,indirect,visible,plane,frustum,frustum_vk,intersects,intersects_lohi,world_box,intersects_box,intersects_extents,cull_boxes,local_planes,tier,Near,Mid,Voxel,Proxy)
use core
use core.math (sqrt)
use core.os.render.viewer.graphics.visibility.hiz as hiz
use core.tbuf (f64buf_new,f64buf_load,f64buf_store,i64buf_store,i64buf_load)

def int Near=0
def int Mid=1
def int Voxel=2
def int Proxy=3

fn create(int count) ptr {
   if count<1 || count>16777216 { return 0 }
   def bytes=8*(32+12*count)
   def p=malloc(bytes)
   if p { memset(p,0,bytes) i64buf_store(p,0,count) }
   p
}

fn release(ptr p) { if p { free(p) } }

fn put(ptr p,int i,f64 x,f64 y,f64 z,f64 radius,f64 ax,f64 ay,f64 az,f64 cutoff,f64 error,f64 parent) bool {
   if !p || i<0 || radius<0.0 || error<0.0 || parent<error { return false }
   def n=i64buf_load(p,0)
   if i>=n { return false }
   def a=32+i
   i64buf_store(p,a+11*n,0)
   f64buf_store(p,a,x) f64buf_store(p,a+n,y) f64buf_store(p,a+2*n,z)
   f64buf_store(p,a+3*n,radius)
   f64buf_store(p,a+4*n,ax) f64buf_store(p,a+5*n,ay) f64buf_store(p,a+6*n,az)
   f64buf_store(p,a+7*n,cutoff) f64buf_store(p,a+8*n,error) f64buf_store(p,a+9*n,parent)
   true
}

fn pack(list meshlets) ptr {
   def p=create(meshlets.len)
   if !p { return 0 }
   mut i=0
   for m in meshlets {
      def b=m.get("bounds")
      if !put(p,i,b.get("center_x"),b.get("center_y"),b.get("center_z"),b.get("radius"),
         b.get("cone_ax"),b.get("cone_ay"),b.get("cone_az"),b.get("cone_cutoff"),
         m.get("cluster_error",0.0),m.get("parent_error",1e30)) { release(p) return 0 }
      i+=1
   }
   p
}

fn plane(ptr p,int index,f64 x,f64 y,f64 z,f64 d) bool {
   if !p || index<0 || index>=6 { return false }
   def length=sqrt(x*x+y*y+z*z)
   if length<1e-12 { return false }
   def j=8+4*index
   f64buf_store(p,j,x/length) f64buf_store(p,j+1,y/length)
   f64buf_store(p,j+2,z/length) f64buf_store(p,j+3,d/length)
   true
}

fn tier(f64 distance,f64 near_limit,f64 voxel_limit,f64 proxy_limit) int {
   if distance>=proxy_limit { return Proxy }
   if distance>=voxel_limit { return Voxel }
   distance>=near_limit ? Mid : Near
}

fn reset_cut(ptr p) {
   "Discard projected error history after changing camera or mesh hierarchy."
   if !p { return }
   def n=i64buf_load(p,0)
   memset(ptr_add(p,8*(32+11*n)),0,8*n)
   i64buf_store(p,1,0)
}

fn select_cut(ptr p,f64 cx,f64 cy,f64 cz,f64 focal_pixels,f64 budget,bool cones=true,bool frustum=true,f64 hysteresis=0.1,ptr depth=0) int {
   if !p { return 0 }
   i64buf_store(p,1,0)
   if focal_pixels<=0.0 || budget<0.0 || hysteresis<0.0 || hysteresis>=1.0 { return 0 }
   def n=i64buf_load(p,0)
   mut i=0
   mut written=0
   while i<n {
      def a=32+i
      def x=f64buf_load(p,a)
      def y=f64buf_load(p,a+n)
      def z=f64buf_load(p,a+2*n)
      def r=f64buf_load(p,a+3*n)
      def dx=x-cx
      def dy=y-cy
      def dz=z-cz
      def distance=sqrt(dx*dx+dy*dy+dz*dz)
      ;; Filter the shared error threshold, not the visibility decision.
      ;; Adjacent cuts therefore agree at their half-open LOD boundary.
      def raw=budget*(distance>r+0.001 ? distance-r : 0.001)/focal_pixels
      def old=f64buf_load(p,a+11*n)
      mut projected=raw
      if old>0.0 && hysteresis>0.0 {
         def lower=raw/(1.0+hysteresis)
         def upper=raw/(1.0-hysteresis)
         projected=old<lower ? lower : (old>upper ? upper : old)
      }
      f64buf_store(p,a+11*n,projected)
      mut accept=f64buf_load(p,a+8*n)<=projected && f64buf_load(p,a+9*n)>projected
      if accept && cones && distance>r {
         def facing=dx*f64buf_load(p,a+4*n)+dy*f64buf_load(p,a+5*n)+dz*f64buf_load(p,a+6*n)
         def cutoff=f64buf_load(p,a+7*n)
         if cutoff>=0.0 && cutoff<1.0 && facing>cutoff*distance+r { accept=false }
      }
      mut j=8
      while accept && frustum && j<32 {
         if x*f64buf_load(p,j)+y*f64buf_load(p,j+1)+z*f64buf_load(p,j+2)+f64buf_load(p,j+3)< -r { accept=false }
         j+=4
      }
      if accept && depth && hiz.occluded(depth,x,y,z,r) { accept=false }
      if accept { i64buf_store(p,32+10*n+written,i) written+=1 }
      i+=1
   }
   i64buf_store(p,1,written)
   written
}

fn visible(ptr p,int k) int {
   if !p || k<0 || k>=i64buf_load(p,1) { return -1 }
   i64buf_load(p,32+10*i64buf_load(p,0)+k)
}

;; Use the rasterizer's depth interval. The symmetric default also
;; covers callers that share the same bounds across both backends.
fn frustum(ptr p,list m) bool { _extract(p,m,false) }

fn frustum_vk(ptr p,list m) bool { _extract(p,m,true) }

fn _extract(ptr p,list m,bool zero_to_one) bool {
   if !p || m.len<16 { return false }
   def a=m.len>=18 ? 2 : 0
   mut i=0
   while i<6 {
      def row=a+(i>>1)
      def sign=(i&1)==0 ? 1.0 : -1.0
      if i==4 && zero_to_one {
         ;; Vulkan clips against z >= 0. Keep normalization for sphere
         ;; radii, and fail open on a singular projection.
         if !plane(p,i,float(m[row]),float(m[row+4]),float(m[row+8]),float(m[row+12])) { return false }
      } elif !plane(p,i,float(m[a+3])+sign*float(m[row]),float(m[a+7])+sign*float(m[row+4]),
         float(m[a+11])+sign*float(m[row+8]),float(m[a+15])+sign*float(m[row+12])) { return false }
      i+=1
   }
   true
}

@jit
fn world_box(list bounds,list m,ptr out) bool {
   "Write the world box of a transformed local box to `out` as six f64: center x, y, z, then half extents."
   if !out || m.len<16 || bounds.len<2 { return false }
   def lo,hi=bounds[0],bounds[1]
   def hx=(float(hi[0])-float(lo[0]))*0.5
   def hy=(float(hi[1])-float(lo[1]))*0.5
   def hz=(float(hi[2])-float(lo[2]))*0.5
   def x,y,z=float(lo[0])+hx,float(lo[1])+hy,float(lo[2])+hz
   def a=m.len>=18 ? 2 : 0
   def xx,xy,xz=float(m[a]),float(m[a+1]),float(m[a+2])
   def yx,yy,yz=float(m[a+4]),float(m[a+5]),float(m[a+6])
   def zx,zy,zz=float(m[a+8]),float(m[a+9]),float(m[a+10])
   store64_f64(out,xx*x+yx*y+zx*z+float(m[a+12]),0)
   store64_f64(out,xy*x+yy*y+zy*z+float(m[a+13]),8)
   store64_f64(out,xz*x+yz*y+zz*z+float(m[a+14]),16)
   store64_f64(out,hx*abs(xx)+hy*abs(yx)+hz*abs(zx),24)
   store64_f64(out,hx*abs(xy)+hy*abs(yy)+hz*abs(zy),32)
   store64_f64(out,hx*abs(xz)+hy*abs(yz)+hz*abs(zz),40)
   true
}

@jit
fn intersects_box(ptr p,ptr box) bool {
   "Plane test of a world box from world_box. It encloses the transformed box, so this culls no part intersects keeps."
   if !p || !box { return true }
   def f64 cx=load64_f64(box,0)
   def f64 cy=load64_f64(box,8)
   def f64 cz=load64_f64(box,16)
   def f64 ex=load64_f64(box,24)
   def f64 ey=load64_f64(box,32)
   def f64 ez=load64_f64(box,40)
   intersects_extents(p,cx,cy,cz,ex,ey,ez)
}

fn intersects_extents(ptr p,f64 cx,f64 cy,f64 cz,f64 ex,f64 ey,f64 ez) bool {
   "Test a world-space box without allocating a temporary bounds buffer."
   if !p { return true }
   mut j=8
   while j<32 {
      def nx,ny,nz=f64buf_load(p,j),f64buf_load(p,j+1),f64buf_load(p,j+2)
      def d=cx*nx+cy*ny+cz*nz+f64buf_load(p,j+3)
      if d< -0.0001 {
         def r=ex*abs(nx)+ey*abs(ny)+ez*abs(nz)
         if d+r< -0.0001 { return false }
      }
      j+=4
   }
   true
}

@jit
fn cull_boxes(ptr p,ptr boxes,ptr flags,int count,ptr slab,int stride,int vis_off) int {
   "Write a visible word per part into slab from the world boxes (six f64 each) and flags (1 test, 2 keep, other values hide). Return how many are visible."
   if !p || !boxes || !flags || !slab { return 0 }
   ;; Hoist all 6 frustum planes and their |normal| components once per call.
   def f64 n0x=f64buf_load(p,8),  n0y=f64buf_load(p,9),  n0z=f64buf_load(p,10), d0=f64buf_load(p,11)
   def f64 a0x=abs(n0x), a0y=abs(n0y), a0z=abs(n0z)
   def f64 n1x=f64buf_load(p,12), n1y=f64buf_load(p,13), n1z=f64buf_load(p,14), d1=f64buf_load(p,15)
   def f64 a1x=abs(n1x), a1y=abs(n1y), a1z=abs(n1z)
   def f64 n2x=f64buf_load(p,16), n2y=f64buf_load(p,17), n2z=f64buf_load(p,18), d2=f64buf_load(p,19)
   def f64 a2x=abs(n2x), a2y=abs(n2y), a2z=abs(n2z)
   def f64 n3x=f64buf_load(p,20), n3y=f64buf_load(p,21), n3z=f64buf_load(p,22), d3=f64buf_load(p,23)
   def f64 a3x=abs(n3x), a3y=abs(n3y), a3z=abs(n3z)
   def f64 n4x=f64buf_load(p,24), n4y=f64buf_load(p,25), n4z=f64buf_load(p,26), d4=f64buf_load(p,27)
   def f64 a4x=abs(n4x), a4y=abs(n4y), a4z=abs(n4z)
   def f64 n5x=f64buf_load(p,28), n5y=f64buf_load(p,29), n5z=f64buf_load(p,30), d5=f64buf_load(p,31)
   def f64 a5x=abs(n5x), a5y=abs(n5y), a5z=abs(n5z)
   mut int seen=0
   mut int i=0
   while i<count {
      def int flag=load8(flags,i)
      mut bool vis=flag==2
      if flag==1 {
         def ptr box=boxes+i*48
         def f64 cx=load64_f64(box,0)
         def f64 cy=load64_f64(box,8)
         def f64 cz=load64_f64(box,16)
         def f64 ex=load64_f64(box,24)
         def f64 ey=load64_f64(box,32)
         def f64 ez=load64_f64(box,40)
         vis=true
         def f64 p0=cx*n0x+cy*n0y+cz*n0z+d0
         if p0< -0.0001 && p0+ex*a0x+ey*a0y+ez*a0z< -0.0001 { vis=false }
         else {
            def f64 p1=cx*n1x+cy*n1y+cz*n1z+d1
            if p1< -0.0001 && p1+ex*a1x+ey*a1y+ez*a1z< -0.0001 { vis=false }
            else {
               def f64 p2=cx*n2x+cy*n2y+cz*n2z+d2
               if p2< -0.0001 && p2+ex*a2x+ey*a2y+ez*a2z< -0.0001 { vis=false }
               else {
                  def f64 p3=cx*n3x+cy*n3y+cz*n3z+d3
                  if p3< -0.0001 && p3+ex*a3x+ey*a3y+ez*a3z< -0.0001 { vis=false }
                  else {
                     def f64 p4=cx*n4x+cy*n4y+cz*n4z+d4
                     if p4< -0.0001 && p4+ex*a4x+ey*a4y+ez*a4z< -0.0001 { vis=false }
                     else {
                        def f64 p5=cx*n5x+cy*n5y+cz*n5z+d5
                        if p5< -0.0001 && p5+ex*a5x+ey*a5y+ez*a5z< -0.0001 { vis=false }
                     }
                  }
               }
            }
         }
      }
      store32(slab+i*stride,vis ? 1 : 0,vis_off)
      if vis { seen+=1 }
      i+=1
   }
   seen
}

fn local_planes(ptr p,list m,ptr out) bool {
   "Transform the six world-space frustum planes into local mesh space. Write six packed f64 vec4 planes. Invalid/non-affine models fail open."
   if !p || !out || m.len<16 { return false }
   def a=m.len>=18 ? 2 : 0
   if float(m[a+3])!=0.0 || float(m[a+7])!=0.0 || float(m[a+11])!=0.0 || float(m[a+15])!=1.0 { return false }
   mut j=0
   while j<16 {
      if !(abs(float(m[a+j]))<=1e30) { return false }
      j+=1
   }
   j=8
   while j<32 {
      def f64 nx=f64buf_load(p,j)
      def f64 ny=f64buf_load(p,j+1)
      def f64 nz=f64buf_load(p,j+2)
      def f64 d=f64buf_load(p,j+3)
      def i=8*(j-8)
      store64_f64(out,nx*float(m[a])+ny*float(m[a+1])+nz*float(m[a+2]),i)
      store64_f64(out,nx*float(m[a+4])+ny*float(m[a+5])+nz*float(m[a+6]),i+8)
      store64_f64(out,nx*float(m[a+8])+ny*float(m[a+9])+nz*float(m[a+10]),i+16)
      store64_f64(out,nx*float(m[a+12])+ny*float(m[a+13])+nz*float(m[a+14])+d,i+24)
      j+=4
   }
   true
}

@jit
fn intersects(ptr p,list bounds,list m) bool {
   "Project a transformed box onto each plane using its three signed half axes."
   if !p || m.len<16 || bounds.len<2 { return true }
   intersects_lohi(p,bounds[0],bounds[1],m)
}

@jit
fn intersects_lohi(ptr p,list lo,list hi,list m) bool {
   "intersects with the box corners passed apart, so a caller holding them separately builds no bounds list."
   if !p || m.len<16 || lo.len<3 || hi.len<3 { return true }
   def hx=(float(hi[0])-float(lo[0]))*0.5
   def hy=(float(hi[1])-float(lo[1]))*0.5
   def hz=(float(hi[2])-float(lo[2]))*0.5
   def x,y,z=float(lo[0])+hx,float(lo[1])+hy,float(lo[2])+hz
   def a=m.len>=18 ? 2 : 0
   def xx,xy,xz=float(m[a]),float(m[a+1]),float(m[a+2])
   def yx,yy,yz=float(m[a+4]),float(m[a+5]),float(m[a+6])
   def zx,zy,zz=float(m[a+8]),float(m[a+9]),float(m[a+10])
   def cx=xx*x+yx*y+zx*z+float(m[a+12])
   def cy=xy*x+yy*y+zy*z+float(m[a+13])
   def cz=xz*x+yz*y+zz*z+float(m[a+14])
   mut j=8
   while j<32 {
      def nx,ny,nz=f64buf_load(p,j),f64buf_load(p,j+1),f64buf_load(p,j+2)
      def d=cx*nx+cy*ny+cz*nz+f64buf_load(p,j+3)
      if d< -0.0001 {
         def r=hx*abs(xx*nx+xy*ny+xz*nz)+hy*abs(yx*nx+yy*ny+yz*nz)+hz*abs(zx*nx+zy*ny+zz*nz)
         if d+r< -0.0001 { return false }
      }
      j+=4
   }
   true
}

fn indirect(ptr p,ptr source,int source_count,ptr out,int capacity,ptr dispatch,int group_size=64) int {
   "Compact a distinct array of 20-byte indexed draw records for the last cut.
   Write the three uint32 workgroup counts for a follow-up compute dispatch."
   if !dispatch { return -1 }
   store32(dispatch,0,0) store32(dispatch,1,4) store32(dispatch,1,8)
   if !p || !source || !out || source==out || group_size<=0 || group_size>1024 { return -1 }
   def count=i64buf_load(p,1)
   if capacity<count || source_count<i64buf_load(p,0) { return -1 }
   def groups=int((count+group_size-1)/group_size)
   if groups>65535 { return -1 }
   mut i=0
   while i<count {
      def id=visible(p,i)
      memcpy(ptr_add(out,20*i),ptr_add(source,20*id),20)
      i+=1
   }
   store32(dispatch,groups,0)
   count
}
