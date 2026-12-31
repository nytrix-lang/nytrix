;; Keywords: rally smash cones blocks barrels destructible debris
;; Loose things for the car to hit: cones, barrels and stacked blocks. Each is
;; one oriented box or drum with swept floor contact. A hard blow
;; breaks a block into chunks. Everything sleeps until a car or a moving
;; neighbour touches it, so a standing wall costs nothing.
module core.os.render.viewer.play.museum.smash(prepare,step,draw,release,reset,count_moving,BODY,SLOT,spot,ray,strike,contact)
use core
use core.os.render.viewer.graphics.geometry.quaternion (qrotate,qinverse)
use core.os.render.viewer.graphics.geometry.vector as vec
use core.math (sqrt,abs,exp,sin,cos)
use core.tbuf (f64buf_new)
use core.math.physics.vehicle as car
use core.math.physics.vehicle_spec as spec
use core.math.physics.bvh (read_f,write_f,low,high)
use core.math.physics.trace as cast
use core.os.render as gfx
use core.os.render.viewer.graphics.geometry.matrix as matrix
use core.os.render.viewer.base.shared (store_vertex64_typed)
use core.os.render.viewer.base.shared.utils as render_utils

;; Slots: position 3, quaternion 4, velocity 3, spin 3, half size 3, mass,
;; look, state (0 empty, 1 asleep, 2 moving), quiet time.
def int BODY=208
def int SLOT=20
def int LOOK=17
def int STATE=18
def int QUIET=19
def int CONE=0
def int BARREL=1
def int BRICK=2
mut ptr _sm_all=0
mut int _sm_spare=0
mut list _sm_meshes=[]
mut list _sm_slabs=[]
mut int _sm_moving=0

fn count_moving() int { _sm_moving }

fn spot(int i,int k) f64 { "A slot of one body, for tests." _sm_all ? read_f(_sm_all,SLOT*i+k) : 0.0 }

fn _add(f64 x,f64 y,f64 z,f64 a,f64 b,f64 c,f64 mass,int look) int {
   mut int i=0
   while i<BODY && read_f(_sm_all,SLOT*i+STATE)>0.5 { i+=1 }
   if i>=BODY {
      ;; Full: the oldest chunk gives way, never a standing piece.
      _sm_spare=(_sm_spare+1)%BODY
      for k in range(BODY) { def int j=(_sm_spare+k)%BODY if read_f(_sm_all,SLOT*j+13)<0.2 { i=j break } }
      if i>=BODY { return -1 }
      _sm_spare=i
   }
   def int o=SLOT*i
   for k in range(SLOT) { write_f(_sm_all,o+k,0.0) }
   write_f(_sm_all,o,x) write_f(_sm_all,o+1,y) write_f(_sm_all,o+2,z) write_f(_sm_all,o+6,1.0)
   write_f(_sm_all,o+13,a) write_f(_sm_all,o+14,b) write_f(_sm_all,o+15,c) write_f(_sm_all,o+16,mass)
   write_f(_sm_all,o+LOOK,float(look)) write_f(_sm_all,o+STATE,1.0)
   i
}

fn reset(list props) {
   "Stand everything up again. props: [kind, x, y, z] with y at the middle."
   if !_sm_all { return }
   for i in range(BODY*SLOT) { write_f(_sm_all,i,0.0) }
   _sm_spare=0 _sm_moving=0
   for i in range(props.len) {
      def p=props[i]
      def str kind=to_str(p[0])
      def f64 x=float(p[1]),y=float(p[2]),z=float(p[3])
      if kind=="cone" { _=_add(x,y,z,0.20,0.31,0.20,3.0,CONE) }
      elif kind=="barrel" { _=_add(x,y,z,0.30,0.44,0.30,24.0,BARREL) }
      else { _=_add(x,y,z,0.34,0.35,0.70,34.0,BRICK+i%3) }
   }
}

fn _ink(int look) int {
   if look==CONE { return 0xff1a5cf0 }
   if look==BARREL { return 0xff2494e6 }
   [0xff8a90a0,0xff2c42c8,0xff787a30][look-BRICK]
}

fn _build(int look) any {
   ;; A unit piece, scaled by the half size when drawn.
   def ptr v=malloc(2700*gfx.VERTEX_STRIDE)
   mut int n=0
   def int ink=_ink(look),pale=0xffd8dcdc
   if look>=BRICK {
      ;; A box with a bevelled rim: six faces, each a little inset.
      for axis in range(3) { for s in [-1.0,1.0] {
            def f64 e=0.96
            mut list c=[]
            for uv in [[-1.0,-1.0],[1.0,-1.0],[1.0,1.0],[-1.0,1.0]] {
               mut list p=[0.0,0.0,0.0]
               p[axis]=float(s) p[(axis+1)%3]=e*float(uv[0]) p[(axis+2)%3]=e*float(uv[1])
               c=c.append(p)
            }
            mut list m=[0.0,0.0,0.0]
            m[axis]=float(s)
            for k in(float(s)>0.0 ? [0,1,2,0,2,3] : [0,2,1,0,3,2]) {
               def p=c[int(k)]
               store_vertex64_typed(v,n,float(p[0]),float(p[1]),float(p[2]),0.0,0.0,ink,-1,float(m[0]),float(m[1]),float(m[2]))
               n+=1
            }
            ;; The bevel down to the neighbours, one strip a side.
            for i in range(4) {
               def a=c[i],b=c[(i+1)%4]
               mut list ao=[],bo=[],w=[]
               for k in range(3) {
                  ao=ao.append(k==axis ? e*float(s) : float(a[k])*(float(a[k])*float(b[k])>0.0 ? 1.0/e : 1.0))
                  bo=bo.append(k==axis ? e*float(s) : float(b[k])*(float(a[k])*float(b[k])>0.0 ? 1.0/e : 1.0))
                  w=w.append(0.7*(k==axis ? float(s) : (float(a[k])*float(b[k])>0.0 ? (float(a[k])>0.0 ? 1.0 : -1.0) : 0.0)))
               }
               for p in(float(s)>0.0 ? [a,ao,bo,a,bo,b] : [a,bo,ao,a,b,bo]) {
                  store_vertex64_typed(v,n,float(p[0]),float(p[1]),float(p[2]),0.0,0.0,ink,-1,float(w[0]),float(w[1]),float(w[2]))
                  n+=1
               }
            }
         } }
   } else {
      ;; Turned: radius and height rows, 1 where the band below is pale. A cone
      ;; stands on a rolled foot and has two collars; a drum has two hoops,
      ;; rolled rims and a lid that lies a little lower.
      def rows=look==CONE ? [[0.96,-1.0,0],[1.0,-0.97,0],[1.0,-0.91,0],[0.95,-0.88,0],[0.70,-0.86,0],[0.66,-0.80,0],[0.515,-0.28,1],[0.395,0.14,0],[0.345,0.32,1],[0.265,0.60,0],[0.17,0.94,0],[0.14,0.99,0],[0.10,1.0,0],[0.08,0.90,0],[0.0,0.88,0]] :
      [[0.0,-0.96,0],[0.90,-0.96,0],[0.93,-1.0,0],[0.985,-1.0,0],[1.0,-0.97,0],[0.955,-0.93,0],[0.955,-0.40,0],[1.0,-0.36,0],[1.0,-0.31,0],[0.955,-0.27,1],[0.955,0.27,0],[1.0,0.31,0],[1.0,0.36,0],[0.955,0.40,0],[0.955,0.93,0],[1.0,0.97,0],[0.985,1.0,0],[0.93,1.0,0],[0.90,0.96,0],[0.0,0.96,0]]
      def int sides=22
      def f64 step=6.283185307/float(sides)
      for i in range(rows.len-1) {
         def a=rows[i],b=rows[i+1]
         def f64 r0=float(a[0]),h0=float(a[1]),r1=float(b[0]),h1=float(b[1])
         def f64 l=1.0/sqrt((r1-r0)*(r1-r0)+(h1-h0)*(h1-h0)),nr=(h1-h0)*l,ny=(r0-r1)*l
         def int tone=int(a[2])==1 ? pale : ink
         for k in range(sides) {
            def f64 t=step*float(k),u=step*float(k+1)
            def q=[[r0,h0,t],[r1,h1,t],[r1,h1,u],[r0,h0,t],[r1,h1,u],[r0,h0,u]]
            for p in q {
               def f64 cx=cos(float(p[2])),cz=sin(float(p[2]))
               store_vertex64_typed(v,n,float(p[0])*cx,float(p[1]),float(p[0])*cz,0.0,0.0,tone,-1,nr*cx,ny,nr*cz)
               n+=1
            }
         }
      }
   }
   def ptr idx=malloc(4*n)
   for i in range(n) { store32(idx,i,4*i) }
   def mesh=gfx.mesh_create_indexed(v,n,idx,n,{"storage":"static","index_type_u32":true,"vc_mode":1})
   free(idx) free(v)
   if is_dict(mesh) {
      ;; The buffers above are ours, already freed.
      mesh["ptr"]=0 mesh["idx_ptr"]=0
      def ptr slab=render_utils.pack_material_slab({"base_color_u32":0xffffffff,"material_u32":0x0000b000,"tex_id":-1})
      mesh["tex_id"]= -1 mesh["vc_mode"]=1 mesh["base_color_u32"]=0xffffffff mesh["material_u32"]=0x0000b000 mesh["material_slab"]=slab
      _sm_slabs=_sm_slabs.append(slab)
   }
   mesh
}

fn prepare(list props,bool visible=true) {
   if _sm_all { return }
   _sm_all=f64buf_new(BODY*SLOT)
   reset(props)
   if visible { for look in range(5) { _sm_meshes=_sm_meshes.append(_build(look)) } }
}

fn _ball(int o) f64 { low(read_f(_sm_all,o+13),low(read_f(_sm_all,o+14),read_f(_sm_all,o+15))) }

fn _wake(int o) { if read_f(_sm_all,o+STATE)==1.0 { write_f(_sm_all,o+STATE,2.0) write_f(_sm_all,o+QUIET,0.0) } }

fn _break(int o,f64 blow) {
   ;; Eight chunks along the long side, each with its share of the motion.
   def f64 a=0.5*read_f(_sm_all,o+13),b=0.5*read_f(_sm_all,o+14),c=0.25*read_f(_sm_all,o+15)
   def f64 x=read_f(_sm_all,o),y=read_f(_sm_all,o+1),z=read_f(_sm_all,o+2),vx=read_f(_sm_all,o+7),vy=read_f(_sm_all,o+8),vz=read_f(_sm_all,o+9)
   def int look=int(read_f(_sm_all,o+LOOK))
   def f64 mass=read_f(_sm_all,o+16)*0.125
   write_f(_sm_all,o+STATE,0.0)
   for i in range(8) {
      def f64 sx=(i&1)==0 ? -1.0 : 1.0,sy=(i&2)==0 ? -1.0 : 1.0,sz=(float(i/4)*2.0-1.0)+0.5*sx
      def int k=_add(x+sx*a,y+sy*b,z+sz*c*1.6,a*(0.72+0.06*float(i%4)),b*(0.95-0.07*float(i%3)),c*(0.85+0.08*float(i%5)),mass,look)
      if k<0 { continue }
      def int p=SLOT*k
      write_f(_sm_all,p+7,vx+sx*blow*0.18) write_f(_sm_all,p+8,vy+(0.6+0.5*sy)*blow*0.14) write_f(_sm_all,p+9,vz+sz*blow*0.18)
      write_f(_sm_all,p+10,sz*blow*0.6) write_f(_sm_all,p+11,sx*blow*0.4) write_f(_sm_all,p+12,-sx*blow*0.6)
      write_f(_sm_all,p+STATE,2.0)
   }
}

fn _rotation(int o) list {
   [read_f(_sm_all,o+3),read_f(_sm_all,o+4),read_f(_sm_all,o+5),read_f(_sm_all,o+6)]
}

;; Intersect in the moving prop's own frame. Clip the drum to its two
;; lids, using the curved side instead of the corners of its bounds.
fn _clip(list p,list dir,list half,bool round_side,f64 limit) list {
   mut f64 enter=0.0,leave=limit
   mut list n=[-float(dir[0]),-float(dir[1]),-float(dir[2])]
   if round_side {
      def f64 x=float(p[0]),z=float(p[2]),dx=float(dir[0]),dz=float(dir[2]),r=float(half[0])
      def f64 a=dx*dx+dz*dz,b=x*dx+z*dz,c=x*x+z*z-r*r,h=b*b-a*c
      if h<0.0 || (a<1e-10 && c>0.0) { return [] }
      if a>=1e-10 {
         leave=low(leave,(-b+sqrt(h))/a)
         enter=high(0.0,(-b-sqrt(h))/a)
         if enter>0.0 { n=[(x+enter*dx)/r,0.0,(z+enter*dz)/r] }
      }
   }
   for k in range(3) {
      if round_side && k!=1 { continue }
      def f64 x=float(p[k]),d=float(dir[k]),h=float(half[k])
      if abs(d)<1e-9 {
         if abs(x)>h { return [] }
         continue
      }
      def f64 s=d>0.0 ? -1.0 : 1.0,t=(s*h-x)/d
      if t>enter { enter=t n=[0.0,0.0,0.0] n[k]=s }
      leave=low(leave,(-s*h-x)/d)
   }
   if enter>=leave { return [] }
   [enter,n]
}

fn ray(list start,list dir,f64 limit) dict {
   "Nearest loose prop before limit. Sight probes never disturb sleepers."
   if !_sm_all { return {} }
   mut dict hit={}
   mut f64 best=limit
   for i in range(BODY) {
      def int o=i*SLOT
      if read_f(_sm_all,o+STATE)<0.5 { continue }
      def f64 x=float(start[0])-read_f(_sm_all,o),y=float(start[1])-read_f(_sm_all,o+1),z=float(start[2])-read_f(_sm_all,o+2)
      def f64 t=low(best,high(0.0,-x*float(dir[0])-y*float(dir[1])-z*float(dir[2])))
      def f64 dx=x+t*float(dir[0]),dy=y+t*float(dir[1]),dz=z+t*float(dir[2])
      if dx*dx+dy*dy+dz*dz>1.0 { continue }
      def rot=_rotation(o),inv=qinverse(rot)
      def half=[read_f(_sm_all,o+13),read_f(_sm_all,o+14),read_f(_sm_all,o+15)]
      def int look=int(read_f(_sm_all,o+LOOK))
      def h=_clip(qrotate(inv,[x,y,z]),qrotate(inv,dir),half,look<BRICK,best)
      if h.len==0 { continue }
      best=float(h[0])
      hit={"slot":o,"t":best,"n":qrotate(rot,h[1]),"steel":look==BARREL}
   }
   hit
}

fn strike(dict hit,list at,list dir,f64 power) {
   "Apply one confirmed hit, including torque from an off-centre strike."
   if !_sm_all || hit.len==0 || power<=0.0 { return }
   def int o=int(hit["slot"])
   def f64 kick=low(9.0,1.9*power/read_f(_sm_all,o+16))
   _wake(o)
   def arm=[float(at[0])-read_f(_sm_all,o),float(at[1])-read_f(_sm_all,o+1),float(at[2])-read_f(_sm_all,o+2)]
   def spin=vec.vcross(arm,dir)
   for k in range(3) {
      write_f(_sm_all,o+7+k,read_f(_sm_all,o+7+k)+float(dir[k])*kick)
      write_f(_sm_all,o+10+k,read_f(_sm_all,o+10+k)+float(spin[k])*kick*4.0)
   }
   if power>=42.0 && int(read_f(_sm_all,o+LOOK))>=BRICK && read_f(_sm_all,o+13)>0.3 { _break(o,kick+3.0) }
}

fn contact(dict b) int {
   "Push against the stack at capsule height and transfer approach speed."
   if !_sm_all { return 0 }
   def f64 foot=float(b["y"])-0.18,top=foot+high(0.39,1.70-1.2*float(b.get("prone",0.0))-0.62*float(b.get("crouch",0.0))-float(b.get("roll_dip",0.0))),r=0.19
   mut int hits=0
   for i in range(BODY) {
      def int o=i*SLOT
      if read_f(_sm_all,o+STATE)<0.5 { continue }
      def f64 x=float(b["x"])-read_f(_sm_all,o),z=float(b["z"])-read_f(_sm_all,o+2)
      if x*x+z*z>1.44 { continue }
      def f64 y=read_f(_sm_all,o+1),h=_tall(o)
      if foot>=y+h || top<=y-h { continue }
      def rot=_rotation(o)
      def p=qrotate(qinverse(rot),[x,low(top-r,high(foot+r,y))-y,z])
      def f64 px=float(p[0]),pz=float(p[2]),a=read_f(_sm_all,o+13),c=read_f(_sm_all,o+15)
      mut f64 dx=px-low(a,high(-a,px)),dz=pz-low(c,high(-c,pz)),reach=r
      if int(read_f(_sm_all,o+LOOK))<BRICK { dx=px dz=pz reach+=a }
      def f64 d=sqrt(dx*dx+dz*dz)
      if d>=reach { continue }
      mut list n=[]
      mut f64 depth=reach-d
      if d>1e-6 { n=[dx/d,0.0,dz/d] }
      elif a-abs(px)<=c-abs(pz) { n=[px<0.0 ? -1.0 : 1.0,0.0,0.0] depth=r+a-abs(px) }
      else { n=[0.0,0.0,pz<0.0 ? -1.0 : 1.0] depth=r+c-abs(pz) }
      def normal=qrotate(rot,n)
      def f64 len=sqrt(float(normal[0])*float(normal[0])+float(normal[2])*float(normal[2]))
      if len<0.01 { continue }
      def f64 nx=float(normal[0])/len,nz=float(normal[2])/len
      b["x"]=float(b["x"])+nx*depth b["z"]=float(b["z"])+nz*depth
      def f64 vx=float(b["vx"]),vz=float(b["vz"]),closing=(read_f(_sm_all,o+7)-vx)*nx+(read_f(_sm_all,o+9)-vz)*nz
      if closing>0.0 {
         def f64 push=low(8.0,closing)*78.0/(78.0+read_f(_sm_all,o+16))
         b["vx"]=vx+nx*(closing-push) b["vz"]=vz+nz*(closing-push)
         _wake(o)
         write_f(_sm_all,o+7,read_f(_sm_all,o+7)-nx*push)
         write_f(_sm_all,o+9,read_f(_sm_all,o+9)-nz*push)
      }
      hits+=1
   }
   hits
}

fn _axes(int o) list {
   def q=_rotation(o)
   [qrotate(q,[1.0,0.0,0.0]),qrotate(q,[0.0,1.0,0.0]),qrotate(q,[0.0,0.0,1.0])]
}

;; Distance from the centre to a support plane along a unit normal.
;; Barrels have circular ends, so spinning about their axis never
;; changes their footprint.
fn _extent(int o,list axes,list n) f64 {
   def f64 y=abs(vec.vdot(axes[1],n))
   def f64 cap=y*read_f(_sm_all,o+14)
   if int(read_f(_sm_all,o+LOOK))<BRICK {
      return cap+read_f(_sm_all,o+13)*sqrt(high(0.0,1.0-y*y))
   }
   cap+abs(vec.vdot(axes[0],n))*read_f(_sm_all,o+13)+abs(vec.vdot(axes[2],n))*read_f(_sm_all,o+15)
}

fn _car(ptr v,int o) bool {
   ;; Project the oriented piece onto the closest chassis feature.
   def f64 x=read_f(_sm_all,o),y=read_f(_sm_all,o+1),z=read_f(_sm_all,o+2)
   def f64 lx=car.local_point(v,x,y,z,0),ly=car.local_point(v,x,y,z,1),lz=car.local_point(v,x,y,z,2)
   def f64 hx=high(read_f(v,spec.TRACK_F),read_f(v,spec.TRACK_R))+0.5*read_f(v,spec.WHEEL_W)
   def f64 z1=read_f(v,spec.BASE_F)+high(0.62,read_f(v,spec.WHEEL_R)),z0=read_f(v,spec.BASE_R)-high(0.70,read_f(v,spec.WHEEL_R))
   def f64 y0=0.35*read_f(v,spec.WHEEL_R)-read_f(v,spec.HEIGHT),y1=0.45
   if abs(lx)>hx+1.0 || ly>y1+1.0 || ly<y0-1.0 || lz<z0-1.0 || lz>z1+1.0 { return false }
   def f64 qx=low(hx,high(-hx,lx)),qy=low(y1,high(y0,ly)),qz=low(z1,high(z0,lz))
   mut f64 dx=lx-qx,dy=ly-qy,dz=lz-qz
   mut f64 far=sqrt(dx*dx+dy*dy+dz*dz),deep=0.0
   if far>=1.0 { return false }
   if far<1e-5 {
      ;; Swallowed whole: leave by the nearest end or side.
      def f64 side=hx-abs(lx),end=low(z1-lz,lz-z0)
      dx=side<end ? (lx>0.0 ? 1.0 : -1.0) : 0.0 dy=0.0 dz=side<end ? 0.0 : (z1-lz<lz-z0 ? 1.0 : -1.0)
      far=1.0 deep=low(side,end)
   } else { deep= -far }
   dx/=far dy/=far dz/=far
   def f64 nx=dx*car.axis_x(v,0)+dy*car.axis_y(v,0)+dz*car.axis_z(v,0),ny=dx*car.axis_x(v,1)+dy*car.axis_y(v,1)+dz*car.axis_z(v,1),nz=dx*car.axis_x(v,2)+dy*car.axis_y(v,2)+dz*car.axis_z(v,2)
   def f64 r=_extent(o,_axes(o),[nx,ny,nz])
   deep+=r
   if deep<=0.0 { return false }
   def f64 px=x-nx*r,py=y-ny*r,pz=z-nz*r
   def f64 rx=car.point_speed(v,px,py,pz,0)-read_f(_sm_all,o+7),ry=car.point_speed(v,px,py,pz,1)-read_f(_sm_all,o+8),rz=car.point_speed(v,px,py,pz,2)-read_f(_sm_all,o+9)
   def f64 closing=rx*nx+ry*ny+rz*nz
   write_f(_sm_all,o,x+nx*deep) write_f(_sm_all,o+1,y+ny*deep) write_f(_sm_all,o+2,z+nz*deep)
   if closing<=0.05 { _wake(o) return false }
   _wake(o)
   def f64 mass=read_f(_sm_all,o+16),heavy=read_f(v,spec.MASS),j=1.12*closing*mass*heavy/(mass+heavy)
   car.push(v,px,py,pz,-nx*j,-ny*j,-nz*j)
   write_f(_sm_all,o+7,read_f(_sm_all,o+7)+nx*j/mass) write_f(_sm_all,o+8,read_f(_sm_all,o+8)+ny*j/mass) write_f(_sm_all,o+9,read_f(_sm_all,o+9)+nz*j/mass)
   write_f(_sm_all,o+10,nz*closing*1.1) write_f(_sm_all,o+11,(rx*nz-rz*nx)*0.7) write_f(_sm_all,o+12,-nx*closing*1.1)
   if closing>9.0 && read_f(_sm_all,o+13)>0.3 && int(read_f(_sm_all,o+LOOK))>=BRICK { _break(o,closing) return true }
   false
}

fn _pair(int a,int b) {
   def f64 dx=read_f(_sm_all,b)-read_f(_sm_all,a),dy=read_f(_sm_all,b+1)-read_f(_sm_all,a+1),dz=read_f(_sm_all,b+2)-read_f(_sm_all,a+2)
   ;; Reject distant pairs before constructing the two local frames.
   if abs(dx)>1.72 || abs(dy)>1.72 || abs(dz)>1.72 { return }
   def aa=_axes(a),bb=_axes(b),delta=[dx,dy,dz]
   mut list axes=aa+bb
   for u in aa { for v in bb { axes=axes.append(vec.vcross(u,v)) } }
   ;; Include radial separation for two drums and for rounded corners.
   for frame in [aa,bb] {
      axes=axes.append(vec.vmad(delta,frame[1],-vec.vdot(delta,frame[1])))
   }
   mut f64 overlap=2.0,nx=0.0,ny=1.0,nz=0.0
   for axis in axes {
      def f64 l2=vec.vdot(axis,axis)
      if l2<1e-10 { continue }
      def n=vec.vscale(axis,1.0/sqrt(l2))
      def f64 sep=vec.vdot(delta,n)
      def f64 depth=_extent(a,aa,n)+_extent(b,bb,n)-abs(sep)
      if depth<=0.0 { return }
      if depth<overlap {
         overlap=depth
         def f64 sign=sep<0.0 ? -1.0 : 1.0
         nx=sign*float(n[0]) ny=sign*float(n[1]) nz=sign*float(n[2])
      }
   }
   def f64 ma=read_f(_sm_all,a+16),mb=read_f(_sm_all,b+16),share=mb/(ma+mb)
   def f64 deep=high(0.0,overlap-0.0005)*0.82
   def f64 into=(read_f(_sm_all,b+7)-read_f(_sm_all,a+7))*nx+(read_f(_sm_all,b+8)-read_f(_sm_all,a+8))*ny+(read_f(_sm_all,b+9)-read_f(_sm_all,a+9))*nz
   ;; A gentle touch leaves a sleeper asleep and only holds the mover up.
   def bool still=read_f(_sm_all,b+STATE)==1.0 && into> -0.7
   if !still { _wake(b) }
   def f64 pa=still ? 1.0 : share,pb=still ? 0.0 : 1.0-share
   write_f(_sm_all,a,read_f(_sm_all,a)-nx*deep*pa) write_f(_sm_all,a+1,read_f(_sm_all,a+1)-ny*deep*pa) write_f(_sm_all,a+2,read_f(_sm_all,a+2)-nz*deep*pa)
   write_f(_sm_all,b,read_f(_sm_all,b)+nx*deep*pb) write_f(_sm_all,b+1,read_f(_sm_all,b+1)+ny*deep*pb) write_f(_sm_all,b+2,read_f(_sm_all,b+2)+nz*deep*pb)
   if into>=0.0 { return }
   def f64 impulse= -into*(into< -1.5 ? 1.12 : 1.0)
   def f64 ja=impulse*pa,jb=impulse*pb
   write_f(_sm_all,a+7,read_f(_sm_all,a+7)-nx*ja) write_f(_sm_all,a+8,read_f(_sm_all,a+8)-ny*ja) write_f(_sm_all,a+9,read_f(_sm_all,a+9)-nz*ja)
   write_f(_sm_all,b+7,read_f(_sm_all,b+7)+nx*jb) write_f(_sm_all,b+8,read_f(_sm_all,b+8)+ny*jb) write_f(_sm_all,b+9,read_f(_sm_all,b+9)+nz*jb)
}

fn _settle(int o,f64 rate,f64 dt) {
   ;; Turn the face nearest to flat down, so nothing rests on a corner.
   def f64 x=read_f(_sm_all,o+3),y=read_f(_sm_all,o+4),z=read_f(_sm_all,o+5),w=read_f(_sm_all,o+6)
   def rows=[2.0*(x*y+z*w),1.0-2.0*(x*x+z*z),2.0*(y*z-x*w)]
   mut int best=0
   for k in range(3) { if abs(float(rows[k]))>abs(float(rows[best])) { best=k } }
   def f64 s=float(rows[best])>0.0 ? 1.0 : -1.0
   def ax=best==0 ? [1.0-2.0*(y*y+z*z),2.0*(x*y+z*w),2.0*(x*z-y*w)] : (best==1 ? [2.0*(x*y-z*w),1.0-2.0*(x*x+z*z),2.0*(y*z+x*w)] : [2.0*(x*z+y*w),2.0*(y*z-x*w),1.0-2.0*(x*x+y*y)])
   ;; Spin that carries the axis to straight up: axis cross up.
   write_f(_sm_all,o+10,read_f(_sm_all,o+10)*(1.0-rate)-s*float(ax[2])*8.0*rate)
   write_f(_sm_all,o+12,read_f(_sm_all,o+12)*(1.0-rate)+s*float(ax[0])*8.0*rate)
   write_f(_sm_all,o+11,read_f(_sm_all,o+11)*(1.0-0.5*rate))
}

fn _tall(int o) f64 {
   ;; Height of the middle above a floor in the present attitude.
   def f64 x=read_f(_sm_all,o+3),y=read_f(_sm_all,o+4),z=read_f(_sm_all,o+5),w=read_f(_sm_all,o+6)
   def f64 up=abs(1.0-2.0*(x*x+z*z))
   if int(read_f(_sm_all,o+LOOK))<BRICK {
      return up*read_f(_sm_all,o+14)+sqrt(high(0.0,1.0-up*up))*read_f(_sm_all,o+13)
   }
   abs(2.0*(x*y+z*w))*read_f(_sm_all,o+13)+up*read_f(_sm_all,o+14)+abs(2.0*(y*z-x*w))*read_f(_sm_all,o+15)
}

fn step(ptr v,ptr q,ptr tree,f64 dt) int {
   "Advance the loose things and let the car hit them. Returns how many broke."
   if !_sm_all || dt<=0.0 { return 0 }
   ;; Bound travel between contact solves, independent of render rate.
   mut int broke=0
   mut f64 remaining=low(0.1,dt)
   while remaining>1e-8 {
      def f64 h=low(1.0/120.0,remaining)
      broke+=_step(v,q,tree,h)
      remaining-=h
   }
   broke
}

fn _step(ptr v,ptr q,ptr tree,f64 dt) int {
   mut int broke=0
   def f64 cx=read_f(v,0),cy=read_f(v,1),cz=read_f(v,2)
   mut list live=[]
   for i in range(BODY) {
      def int o=SLOT*i
      if read_f(_sm_all,o+STATE)<0.5 { continue }
      def f64 dx=read_f(_sm_all,o)-cx,dy=read_f(_sm_all,o+1)-cy,dz=read_f(_sm_all,o+2)-cz
      if dx*dx+dy*dy+dz*dz<30.0 && car.speed(v)>0.3 { if _car(v,o) { broke+=1 continue } }
      if read_f(_sm_all,o+STATE)==2.0 { live=live.append(o) }
   }
   _sm_moving=live.len
   if live.len==0 { return broke }
   for o in live {
      ;; What stood on this one has nothing under it now.
      if read_f(_sm_all,o+QUIET)>0.0 { continue }
      for i in range(BODY) {
         def int p=SLOT*i
         if read_f(_sm_all,p+STATE)!=1.0 { continue }
         def f64 dx=abs(read_f(_sm_all,p)-read_f(_sm_all,o)),dy=read_f(_sm_all,p+1)-read_f(_sm_all,o+1),dz=abs(read_f(_sm_all,p+2)-read_f(_sm_all,o+2))
         if dy>0.25 && dy<1.0 && dx<0.7 && dz<1.1 { _wake(p) }
      }
   }
   for a in live { for i in range(BODY) {
         def int b=SLOT*i
         if b!=a && read_f(_sm_all,b+STATE)>0.5 && (read_f(_sm_all,b+STATE)==1.0 || b>a) { _pair(a,b) }
      } }
   for o in live {
      if read_f(_sm_all,o+STATE)<0.5 { continue }
      write_f(_sm_all,o+8,read_f(_sm_all,o+8)-9.81*dt)
      def f64 vx=read_f(_sm_all,o+7),vy=read_f(_sm_all,o+8),vz=read_f(_sm_all,o+9),r=_ball(o),drop=_tall(o)-r
      ;; The ball rides at the bottom of the box.
      def f64 x=read_f(_sm_all,o),y=read_f(_sm_all,o+1)-drop,z=read_f(_sm_all,o+2)
      mut f64 t=1.0
      mut bool down=false
      mut f64 lift=0.0
      if cast.recover(q,tree,x,y,z,r) { lift=high(0.0,-cast.fraction(q))*high(0.0,cast.normal(q,1)) }
      if cast.sphere(q,tree,x,y+lift,z,vx*dt,vy*dt,vz*dt,r) {
         t=high(0.0,cast.fraction(q)-0.005) down=cast.normal(q,1)>0.5
         def f64 nx=cast.normal(q,0),ny=cast.normal(q,1),nz=cast.normal(q,2),into=low(0.0,vx*nx+vy*ny+vz*nz),back=into< -1.5 ? 1.28 : 1.0,drag=exp(-4.6*dt)
         write_f(_sm_all,o+7,(vx-back*into*nx)*drag) write_f(_sm_all,o+8,vy-back*into*ny) write_f(_sm_all,o+9,(vz-back*into*nz)*drag)
      }
      ;; Contact consumes only the normal motion. Spending the rest of
      ;; the step on the tangent lets pieces slide rather than freeze.
      def f64 left=dt*(1.0-t)
      if left>0.0 {
         cast.slide(q,tree,x+vx*dt*t,y+lift+vy*dt*t,z+vz*dt*t,
            read_f(_sm_all,o+7)*left,read_f(_sm_all,o+8)*left,read_f(_sm_all,o+9)*left,r)
         write_f(_sm_all,o,cast.position(q,0)) write_f(_sm_all,o+1,cast.position(q,1)+drop) write_f(_sm_all,o+2,cast.position(q,2))
      } else {
         write_f(_sm_all,o,x+vx*dt) write_f(_sm_all,o+1,y+lift+drop+vy*dt) write_f(_sm_all,o+2,z+vz*dt)
      }
      def f64 pace=read_f(_sm_all,o+7)*read_f(_sm_all,o+7)+read_f(_sm_all,o+8)*read_f(_sm_all,o+8)+read_f(_sm_all,o+9)*read_f(_sm_all,o+9)
      if down { _settle(o,low(1.0,dt*(pace<9.0 ? 9.0 : 2.5)),dt) }
      def f64 a=0.5*dt*read_f(_sm_all,o+10),b=0.5*dt*read_f(_sm_all,o+11),c=0.5*dt*read_f(_sm_all,o+12)
      def f64 qx=read_f(_sm_all,o+3),qy=read_f(_sm_all,o+4),qz=read_f(_sm_all,o+5),qw=read_f(_sm_all,o+6)
      def f64 ex=qx+a*qw+b*qz-c*qy,ey=qy+b*qw+c*qx-a*qz,ez=qz+c*qw+a*qy-b*qx,ew=qw-a*qx-b*qy-c*qz,l=1.0/sqrt(ex*ex+ey*ey+ez*ez+ew*ew)
      write_f(_sm_all,o+3,ex*l) write_f(_sm_all,o+4,ey*l) write_f(_sm_all,o+5,ez*l) write_f(_sm_all,o+6,ew*l)
      def f64 turning=abs(read_f(_sm_all,o+10))+abs(read_f(_sm_all,o+11))+abs(read_f(_sm_all,o+12))
      def f64 quiet=pace<0.06 && turning<0.5 ? read_f(_sm_all,o+QUIET)+dt : 0.0
      write_f(_sm_all,o+QUIET,quiet)
      if quiet>0.5 || read_f(_sm_all,o+1)< -40.0 {
         write_f(_sm_all,o+STATE,read_f(_sm_all,o+1)< -40.0 ? 0.0 : 1.0)
         for k in range(7,13) { write_f(_sm_all,o+k,0.0) }
      }
   }
   broke
}

fn draw(list world,list eye,bool shadow) {
   if !_sm_all || _sm_meshes.len==0 { return }
   gfx.set_unlit(false)
   mut m=matrix.mat4_identity()
   for i in range(BODY) {
      def int o=SLOT*i
      if read_f(_sm_all,o+STATE)<0.5 { continue }
      def f64 px=read_f(_sm_all,o),py=read_f(_sm_all,o+1),pz=read_f(_sm_all,o+2),far=abs(px-float(eye[0]))+abs(pz-float(eye[2]))
      gfx.set_model_matrix(world)
      if far>(shadow ? 70.0 : 260.0) || !gfx.world_box_visible(px,py,pz,0.8,0.8,0.8,true) { continue }
      def f64 x=read_f(_sm_all,o+3),y=read_f(_sm_all,o+4),z=read_f(_sm_all,o+5),w=read_f(_sm_all,o+6)
      def f64 a=read_f(_sm_all,o+13),b=read_f(_sm_all,o+14),c=read_f(_sm_all,o+15)
      m[2]=a*(1.0-2.0*(y*y+z*z)) m[3]=a*2.0*(x*y+z*w) m[4]=a*2.0*(x*z-y*w)
      m[6]=b*2.0*(x*y-z*w) m[7]=b*(1.0-2.0*(x*x+z*z)) m[8]=b*2.0*(y*z+x*w)
      m[10]=c*2.0*(x*z+y*w) m[11]=c*2.0*(y*z-x*w) m[12]=c*(1.0-2.0*(x*x+y*y))
      m[14]=px m[15]=py m[16]=pz
      gfx.set_model_matrix(matrix.mat4_mul(world,m))
      _=gfx.draw_mesh(_sm_meshes[int(read_f(_sm_all,o+LOOK))])
   }
   gfx.set_unlit(true)
   gfx.set_model_matrix(world)
}

fn release() {
   for m in _sm_meshes { if is_dict(m) { m["material_slab"]=0 _=gfx.mesh_destroy(m) } }
   for p in _sm_slabs { if p { free(p) } }
   if _sm_all { free(_sm_all) }
   _sm_all=0 _sm_meshes=[] _sm_slabs=[] _sm_moving=0 _sm_spare=0
}
