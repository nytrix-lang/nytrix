module core.os.render.viewer.engine.world.parts.effects(burst,gizmo,fog,basin,advance,showcase,forms,fountain,reset,ground,bounce_speed,muzzle,flash,tracer,beam,outline,jet,ribbon,impact,blast,stun,splash,wake,bubbles,drip,spray,burn,solids,draw,counts,bounces,release)
use core.os.render.viewer.engine.world.ground.island as island
use core.os.render.viewer.engine.world.exhibits.plan as plan
use core
use core.math (sin,cos,sqrt,exp)
use core.math.physics.bvh (low,high,read_f,write_f)
use core.math.physics.trace as cast
use core.os.time (ticks)
use core.os.render as gfx
use core.common as cmn
use core.os.render.viewer.base.shared (store_vertex64_typed,OFF_U2)
use core.os.render.viewer.graphics.geometry.vector as v

;; CPU particles and decals for the practice range. Every spark, puff, casing,
;; flash and bullet hole of a frame lands in one vertex buffer and one draw.
;; Shapes fade at their edges through vertex alpha, so nothing shows a rim.
;; Pools are flat memory of fixed size: a long firing session allocates
;; nothing per particle and costs no more than a short one.
def int MAX_PARTICLES=512
def int MAX_DECALS=96
def int MAX_VERTS=36000
def f64 DECAL_LIFE=24.0
def f64 FLOOR_Y=0.0

;; Particle: kind, xyz, velocity, age, life, size, rgba, spin, growth.
;; Kinds: 0 spark streak, 1 smoke, 2 casing, 3 dust, 4 chip, 9 water bead,
;; 10 ripple, 11 bubble. The last three keep the water level as `growth`,
;; except the ripple, whose growth is its reach.
def int SLOT=16

;; Decal: xyz, two surface axes, age, radius, spin, material.
def int MARK=13
mut ptr _fx_pool=0
mut int _fx_live=0
mut ptr _fx_marks=0
mut int _fx_marked=0
mut int _fx_next_mark=0
mut ptr _fx_mesh=0

;; Fire balls, chips and brass are solid: they go to their own buffer and
;; are drawn with depth, so they hide and are hidden like any other thing.
mut ptr _fx_solid=0

;; See-through particles, drawn far to near: distance bands of linked lists.
def int BANDS=96
mut ptr _fx_band=0
mut ptr _fx_link=0

;; Scratch corners of one toon ball (42 x 3) and the unit icosphere in the
;; same flat layout, so drawing a ball allocates nothing.
mut ptr _fx_ball=0
mut ptr _fx_unit=0
mut ptr _fx_faces=0
mut int _fx_verts=0
mut int _fx_last_ns=0
mut int _fx_seed=12345
mut int _fx_bounced=0
mut f64 _fx_struck=0.0

;; Collision tree of the scene, for whatever falls.
mut ptr _fx_ground=0
mut ptr _fx_query=0

fn ground(ptr tree) { _fx_ground=tree }

fn _open() {
   if _fx_pool { return }
   _fx_pool=malloc(MAX_PARTICLES*SLOT*8)
   _fx_marks=malloc(MAX_DECALS*MARK*8)
   _fx_mesh=malloc(MAX_VERTS*gfx.VERTEX_STRIDE) _fx_solid=malloc(MAX_VERTS*gfx.VERTEX_STRIDE)
   _fx_band=malloc(4*BANDS) _fx_link=malloc(4*MAX_PARTICLES)
   _fx_ball=malloc(42*3*8)
   _fx_unit=malloc(42*3*8)
   ;; Read the face table once: indexing a module list literal in the draw
   ;; loop rebuilt it on every read and grew the heap by about 1 GB.
   _fx_faces=malloc(240*8)
   def faces=_ico_f
   for i in range(240) { write_f(_fx_faces,i,float(int(faces[i])*3)) }
   def corners=_ico_v
   for i in range(42) {
      def corner=corners[i]
      for k in range(3) { write_f(_fx_unit,i*3+k,float(corner[k])) }
   }
}

fn release() {
   if _rim { free(_rim) _rim=0 }
   if _fx_pool { free(_fx_pool) free(_fx_marks) free(_fx_mesh) free(_fx_solid) free(_fx_band) free(_fx_link) free(_fx_ball) free(_fx_unit) free(_fx_faces) }
   _fx_pool=0 _fx_marks=0 _fx_mesh=0 _fx_solid=0 _fx_band=0 _fx_link=0 _fx_ball=0 _fx_unit=0 _fx_faces=0 _fx_ground=0
   reset()
}

fn reset() {
   _fx_live=0 _fx_marked=0 _fx_next_mark=0 _fx_verts=0 _fx_last_ns=0 _fx_bounced=0 _fx_struck=0.0
}

fn counts() list { [_fx_live,_fx_marked] }

fn bounces() int {
   "Casings that struck the floor since the last call."
   def int n=_fx_bounced
   _fx_bounced=0
   n
}

fn bounce_speed() f64 {
   "Hardest casing strike in metres per second since the last call."
   def f64 s=_fx_struck
   _fx_struck=0.0
   s
}

fn _rand() f64 {
   _fx_seed=(_fx_seed*1103515245+12345)&0x7fffffff
   float((_fx_seed>>8)&0xffff)/65535.0
}

fn _ortho(list n) list {
   def list helper=v.vdot(n,[0.0,1.0,0.0])>0.9 || v.vdot(n,[0.0,1.0,0.0])< -0.9 ? [1.0,0.0,0.0] : [0.0,1.0,0.0]
   def a=v.vunit(v.vcross(n,helper))
   [a,v.vcross(n,a)]
}

fn _rgba(f64 r,f64 g,f64 b,f64 a) int {
   def int ri=int(low(1.0,high(0.0,r))*255.0),gi=int(low(1.0,high(0.0,g))*255.0)
   def int bi=int(low(1.0,high(0.0,b))*255.0),ai=int(low(1.0,high(0.0,a))*255.0)
   ri|(gi<<8)|(bi<<16)|(ai<<24)
}

fn _vert(f64 x,f64 y,f64 z,int color) {
   if _fx_verts>=MAX_VERTS { return }
   store_vertex64_typed(_fx_mesh,_fx_verts,x,y,z,0.0,0.0,color)
   _fx_verts+=1
}

;; `band` selects the shape the shader draws; see effectColor in lit.frag.glsl.
fn _vertex(f64 x,f64 y,f64 z,int color,f64 band,f64 v,f64 nx=0.0,f64 ny=1.0,f64 nz=0.0) {
   if _fx_verts>=MAX_VERTS { return }
   store_vertex64_typed(_fx_mesh,_fx_verts,x,y,z,band,v,color,0,nx,ny,nz)
   _fx_verts+=1
}

;; Card that faces the eye. Kind 1 is a lit puff, kind 3 a soft glow.
fn _card(list eye,f64 x,f64 y,f64 z,f64 r,int kind,int seed,int color) {
   if !gfx.vk_available() {
      _face(eye,x,y,z,r,float(seed)*0.43,10,color,color&0xffffff)
      return
   }
   mut f64 dx=float(eye[0])-x,dy=float(eye[1])-y,dz=float(eye[2])-z
   def f64 length=sqrt(dx*dx+dy*dy+dz*dz)
   if length<0.05 || _fx_verts+6>MAX_VERTS { return }
   dx/=length dy/=length dz/=length
   def f64 flat=sqrt(dx*dx+dz*dz)
   def f64 ax=(flat>0.001 ? dz/flat : 1.0)*r,az=(flat>0.001 ? -dx/flat : 0.0)*r
   def f64 bx=dy*az,by=dz*ax-dx*az,bz=-dy*ax
   def f64 u=float(kind)*8.0,v=float(seed)*4.0
   _vertex(x-ax-bx,y-by,z-az-bz,color,u-1.0,v-1.0) _vertex(x+ax-bx,y-by,z+az-bz,color,u+1.0,v-1.0) _vertex(x+ax+bx,y+by,z+az+bz,color,u+1.0,v+1.0)
   _vertex(x-ax-bx,y-by,z-az-bz,color,u-1.0,v-1.0) _vertex(x+ax+bx,y+by,z+az+bz,color,u+1.0,v+1.0) _vertex(x-ax+bx,y+by,z-az+bz,color,u-1.0,v+1.0)
}

;; Spent brass: a real tube with a rim, a neck and a closed head.
fn _brass(f64 x,f64 y,f64 z,f64 turn,f64 pitch,f64 radius,f64 length,int color) {
   def f64 cx=cos(turn)*cos(pitch),cy=sin(pitch),cz=sin(turn)*cos(pitch)
   def f64 sx=-sin(turn),sz=cos(turn)
   def f64 ux=cy*sz,uy=cz*sx-cx*sz,uz=-cy*sx
   def f64 h=length*0.5
   def int dark=_rgba(0.10,0.07,0.04,1.0)
   for i in range(8) {
      def f64 a=float(i)*0.7853981633974483,b=a+0.7853981633974483
      def f64 ca=cos(a),sa=sin(a),cb=cos(b),sb=sin(b)
      def f64 px=sx*ca+ux*sa,py=uy*sa,pz=sz*ca+uz*sa,qx=sx*cb+ux*sb,qy=uy*sb,qz=sz*cb+uz*sb
      mut f64 t0=-h,r0=radius*1.06
      for ring in [[-0.84,1.06],[-0.78,0.88],[0.52,1.0],[0.70,0.74],[1.0,0.74]] {
         def f64 t1=h*float(ring[0]),r1=radius*float(ring[1])
         _vertex(x+cx*t0+px*r0,y+cy*t0+py*r0,z+cz*t0+pz*r0,color,16.0,0.08,px,py,pz)
         _vertex(x+cx*t1+px*r1,y+cy*t1+py*r1,z+cz*t1+pz*r1,color,16.0,0.08,px,py,pz)
         _vertex(x+cx*t1+qx*r1,y+cy*t1+qy*r1,z+cz*t1+qz*r1,color,16.0,0.08,qx,qy,qz)
         _vertex(x+cx*t0+px*r0,y+cy*t0+py*r0,z+cz*t0+pz*r0,color,16.0,0.08,px,py,pz)
         _vertex(x+cx*t1+qx*r1,y+cy*t1+qy*r1,z+cz*t1+qz*r1,color,16.0,0.08,qx,qy,qz)
         _vertex(x+cx*t0+qx*r0,y+cy*t0+qy*r0,z+cz*t0+qz*r0,color,16.0,0.08,qx,qy,qz)
         t0=t1 r0=r1
      }
      for end in range(2) {
         def f64 t=end==0 ? -h : h*0.99,r=radius*(end==0 ? 1.06 : 0.70),s=end==0 ? -1.0 : 1.0
         def int shade=end==0 ? color : dark
         _vertex(x+cx*t,y+cy*t,z+cz*t,shade,16.0,0.15,cx*s,cy*s,cz*s)
         _vertex(x+cx*t+px*r,y+cy*t+py*r,z+cz*t+pz*r,shade,16.0,0.15,cx*s,cy*s,cz*s)
         _vertex(x+cx*t+qx*r,y+cy*t+qy*r,z+cz*t+qz*r,shade,16.0,0.15,cx*s,cy*s,cz*s)
      }
   }
}

;; Broken stone: a skewed tetrahedron, matte.
fn _shard(f64 x,f64 y,f64 z,f64 turn,f64 pitch,f64 r,int color) {
   def f64 a=cos(turn)*r,b=sin(turn)*r,c=cos(pitch)*r,d=sin(pitch)*r
   def list p=[[x+a,y+d*0.4,z+b],[x-b*0.8,y-c*0.5,z+a*0.7],[x-a*0.5,y+c*0.6,z-b],[x+b*0.4,y-d*0.9,z-a*0.9]]
   for f in [[0,1,2],[0,2,3],[0,3,1],[1,3,2]] {
      def list i=p[f[0]],j=p[f[1]],k=p[f[2]],raw=v.vcross(v.vsub(j,i),v.vsub(k,i))
      ;; A chip shrinks away at the end: with no area left it has no normal.
      if v.vdot(raw,raw)<1e-17 { continue }
      def n=v.vunit(raw)
      for q in [i,j,k] { _vertex(float(q[0]),float(q[1]),float(q[2]),color,16.0,1.0,float(n[0]),float(n[1]),float(n[2])) }
   }
}

;; Unit icosphere, one subdivision: 42 corners, 80 faces.
def list _ico_v=[[-0.5257,0.8507,0.0000],[0.5257,0.8507,0.0000],[-0.5257,-0.8507,0.0000],[0.5257,-0.8507,0.0000],[0.0000,-0.5257,0.8507],[0.0000,0.5257,0.8507],[0.0000,-0.5257,-0.8507],[0.0000,0.5257,-0.8507],[0.8507,0.0000,-0.5257],[0.8507,0.0000,0.5257],[-0.8507,0.0000,-0.5257],[-0.8507,0.0000,0.5257],[-0.8090,0.5000,0.3090],[-0.5000,0.3090,0.8090],[-0.3090,0.8090,0.5000],[0.3090,0.8090,0.5000],[0.0000,1.0000,0.0000],[0.3090,0.8090,-0.5000],[-0.3090,0.8090,-0.5000],[-0.5000,0.3090,-0.8090],[-0.8090,0.5000,-0.3090],[-1.0000,0.0000,0.0000],[0.5000,0.3090,0.8090],[0.8090,0.5000,0.3090],[-0.5000,-0.3090,0.8090],[0.0000,0.0000,1.0000],[-0.8090,-0.5000,-0.3090],[-0.8090,-0.5000,0.3090],[0.0000,0.0000,-1.0000],[-0.5000,-0.3090,-0.8090],[0.8090,0.5000,-0.3090],[0.5000,0.3090,-0.8090],[0.8090,-0.5000,0.3090],[0.5000,-0.3090,0.8090],[0.3090,-0.8090,0.5000],[-0.3090,-0.8090,0.5000],[0.0000,-1.0000,0.0000],[-0.3090,-0.8090,-0.5000],[0.3090,-0.8090,-0.5000],[0.5000,-0.3090,-0.8090],[0.8090,-0.5000,-0.3090],[1.0000,0.0000,0.0000]]
def list _ico_f=[0,12,14,11,13,12,5,14,13,12,13,14,0,14,16,5,15,14,1,16,15,14,15,16,0,16,18,1,17,16,7,18,17,16,17,18,0,18,20,7,19,18,10,20,19,18,19,20,0,20,12,10,21,20,11,12,21,20,21,12,1,15,23,5,22,15,9,23,22,15,22,23,5,13,25,11,24,13,4,25,24,13,24,25,11,21,27,10,26,21,2,27,26,21,26,27,10,19,29,7,28,19,6,29,28,19,28,29,7,17,31,1,30,17,8,31,30,17,30,31,3,32,34,9,33,32,4,34,33,32,33,34,3,34,36,4,35,34,2,36,35,34,35,36,3,36,38,2,37,36,6,38,37,36,37,38,3,38,40,6,39,38,8,40,39,38,39,40,3,40,32,8,41,40,9,32,41,40,41,32,4,33,25,9,22,33,5,25,22,33,22,25,2,35,27,4,24,35,11,27,24,35,24,27,6,37,29,2,26,37,10,29,26,37,26,29,8,39,31,6,28,39,7,31,28,39,28,31,9,41,23,8,30,41,1,23,30,41,30,23]

;; Toon puff: a round ball whose faces take one of three colours by how
;; they face the sun (shadow, body, highlight), computed here and drawn
;; unlit so the bands stay crisp, as in stylized VFX packs.
fn _ball(f64 x,f64 y,f64 z,f64 r,f64 seed,int hi,int body,int shade) {
   if _fx_verts+240>MAX_VERTS { return }
   if !_fx_ball { return }
   for i in range(42) {
      def f64 lump=r*(1.0+0.035*sin(seed*3.1+float(i)*2.39))
      write_f(_fx_ball,i*3,x+read_f(_fx_unit,i*3)*lump)
      write_f(_fx_ball,i*3+1,y+read_f(_fx_unit,i*3+1)*lump)
      write_f(_fx_ball,i*3+2,z+read_f(_fx_unit,i*3+2)*lump)
   }
   for f in range(80) {
      def int ia=int(read_f(_fx_faces,f*3)),ib=int(read_f(_fx_faces,f*3+1)),ic=int(read_f(_fx_faces,f*3+2))
      ;; Sun up and to one side; face normal from the unit corners.
      def f64 lit=0.33*((read_f(_fx_unit,ia)+read_f(_fx_unit,ib)+read_f(_fx_unit,ic))*0.36+(read_f(_fx_unit,ia+1)+read_f(_fx_unit,ib+1)+read_f(_fx_unit,ic+1))*0.86+(read_f(_fx_unit,ia+2)+read_f(_fx_unit,ib+2)+read_f(_fx_unit,ic+2))*0.36)
      def int c=lit>0.42 ? hi : (lit>-0.18 ? body : shade)
      _vert(read_f(_fx_ball,ia),read_f(_fx_ball,ia+1),read_f(_fx_ball,ia+2),c)
      _vert(read_f(_fx_ball,ib),read_f(_fx_ball,ib+1),read_f(_fx_ball,ib+2),c)
      _vert(read_f(_fx_ball,ic),read_f(_fx_ball,ic+1),read_f(_fx_ball,ic+2),c)
   }
}

;; Disc with a bright centre and a transparent rim, in the plane (a,b).
fn _disc(f64 x,f64 y,f64 z,f64 ax,f64 ay,f64 az,f64 bx,f64 by,f64 bz,f64 r,f64 spin,int sides,int centre,int rim) {
   if _fx_verts+sides*3>MAX_VERTS { return }
   def f64 step=6.283185307/float(sides)
   mut f64 px=cos(spin)*r,py=sin(spin)*r
   for i in range(1,sides+1) {
      def f64 angle=spin+step*float(i)
      def f64 qx=cos(angle)*r,qy=sin(angle)*r
      _vert(x,y,z,centre)
      _vert(x+ax*px+bx*py,y+ay*px+by*py,z+az*px+bz*py,rim)
      _vert(x+ax*qx+bx*qy,y+ay*qx+by*qy,z+az*qx+bz*qy,rim)
      px=qx py=qy
   }
}

fn _face(list eye,f64 x,f64 y,f64 z,f64 r,f64 spin,int sides,int centre,int rim) {
   ;; Right and up of a card at xyz that looks at the eye.
   mut f64 dx=float(eye[0])-x,dy=float(eye[1])-y,dz=float(eye[2])-z
   def f64 length=sqrt(dx*dx+dy*dy+dz*dz)
   if length<0.02 { return }
   dx/=length dy/=length dz/=length
   def f64 flat=sqrt(dx*dx+dz*dz)
   def f64 ax=flat>0.001 ? dz/flat : 1.0,az=flat>0.001 ? -dx/flat : 0.0
   _disc(x,y,z,ax,0.0,az,dy*az,dz*ax-dx*az,-dy*ax,r,spin,sides,centre,rim)
}

;; Streak from tail to head, always turned toward the eye.
fn _streak(list eye,f64 x0,f64 y0,f64 z0,f64 x1,f64 y1,f64 z1,f64 width,int tail,int head) {
   def f64 dx=x1-x0,dy=y1-y0,dz=z1-z0
   def f64 ex=float(eye[0])-x1,ey=float(eye[1])-y1,ez=float(eye[2])-z1
   def f64 nx=dy*ez-dz*ey,ny=dz*ex-dx*ez,nz=dx*ey-dy*ex
   def f64 n=sqrt(nx*nx+ny*ny+nz*nz)
   if n<0.0000001 { return }
   def f64 s=0.5*width/n
   def f64 ox=nx*s,oy=ny*s,oz=nz*s
   if tail!=head {
      ;; Sparks and tracers: the shader fades them along and across.
      _vertex(x0-ox,y0-oy,z0-oz,head,31.0,0.0) _vertex(x1-ox,y1-oy,z1-oz,head,31.0,1.0) _vertex(x1+ox,y1+oy,z1+oz,head,33.0,1.0)
      _vertex(x0-ox,y0-oy,z0-oz,head,31.0,0.0) _vertex(x1+ox,y1+oy,z1+oz,head,33.0,1.0) _vertex(x0+ox,y0+oy,z0+oz,head,33.0,0.0)
      return
   }
   _vert(x0-ox,y0-oy,z0-oz,tail) _vert(x1-ox,y1-oy,z1-oz,head) _vert(x1+ox,y1+oy,z1+oz,head)
   _vert(x0-ox,y0-oy,z0-oz,tail) _vert(x1+ox,y1+oy,z1+oz,head) _vert(x0+ox,y0+oy,z0+oz,tail)
}

fn _add(int kind,f64 x,f64 y,f64 z,f64 vx,f64 vy,f64 vz,f64 life,f64 size,f64 r,f64 g,f64 b,f64 a,f64 grow=2.6) {
   _open()
   ;; A full pool replaces a random particle, so a new shot always shows.
   def int i=_fx_live<MAX_PARTICLES ? _fx_live : int(_rand()*float(MAX_PARTICLES-1))
   if _fx_live<MAX_PARTICLES { _fx_live+=1 }
   def int o=i*SLOT
   write_f(_fx_pool,o,float(kind))
   write_f(_fx_pool,o+1,x) write_f(_fx_pool,o+2,y) write_f(_fx_pool,o+3,z)
   write_f(_fx_pool,o+4,vx) write_f(_fx_pool,o+5,vy) write_f(_fx_pool,o+6,vz)
   write_f(_fx_pool,o+7,0.0) write_f(_fx_pool,o+8,life) write_f(_fx_pool,o+9,size)
   write_f(_fx_pool,o+10,r) write_f(_fx_pool,o+11,g) write_f(_fx_pool,o+12,b) write_f(_fx_pool,o+13,a)
   write_f(_fx_pool,o+14,_rand()*6.283185307) write_f(_fx_pool,o+15,grow)
}

;; Particle thrown along `dir` with a random spread across (a,b).
fn _throw(int kind,list p,list dir,list a,list b,f64 spread,f64 speed,f64 life,f64 size,f64 r,f64 g,f64 bl,f64 alpha,f64 grow=2.6) {
   def f64 turn=_rand()*6.283185307,rad=sqrt(_rand())*spread
   def f64 ca=cos(turn)*rad,sb=sin(turn)*rad
   def f64 x=float(dir[0])+float(a[0])*ca+float(b[0])*sb
   def f64 y=float(dir[1])+float(a[1])*ca+float(b[1])*sb
   def f64 z=float(dir[2])+float(a[2])*ca+float(b[2])*sb
   def f64 s=speed/sqrt(x*x+y*y+z*z+0.000001)
   _add(kind,p[0],p[1],p[2],x*s,y*s,z*s,life,size,r,g,bl,alpha,grow)
}

;; Soft shapes of flight. The shader draws kind 12 as vapour: `v` runs along
;; the trail, the fraction of `u` across it.
fn ribbon(list eye,ptr points,int from,int count,f64 life,f64 thin,f64 wide,f64 seed,f64 heat=0.0) {
   "A trail through `count` points of x, y, z, age and strength, newest first, that widens and fades with age. `heat` starts it as blue light instead of mist."
   if count<3 || _fx_verts+6*count>MAX_VERTS { return }
   _open()
   def f64 ex=float(eye[0]),ey=float(eye[1]),ez=float(eye[2])
   mut f64 lx=0.0,ly=0.0,lz=0.0,rx=0.0,ry=0.0,rz=0.0,run=seed,was_run=seed
   mut int was=0
   for i in range(count) {
      def int o=from+5*i,p=from+5*(i>0 ? i-1 : 0),n=from+5*(i+1<count ? i+1 : i)
      def f64 x=read_f(points,o),y=read_f(points,o+1),z=read_f(points,o+2),t=low(1.0,read_f(points,o+3)/life)
      def f64 dx=read_f(points,p)-read_f(points,n),dy=read_f(points,p+1)-read_f(points,n+1),dz=read_f(points,p+2)-read_f(points,n+2)
      def f64 vx=ex-x,vy=ey-y,vz=ez-z
      def f64 cx=dy*vz-dz*vy,cy=dz*vx-dx*vz,cz=dx*vy-dy*vx,c=sqrt(cx*cx+cy*cy+cz*cz)
      if c<0.0000001 { continue }
      def f64 half=(thin+(wide-thin)*sqrt(t))/c
      ;; Fade in off the limb, out with age, and before the lens.
      def f64 near=low(1.0,high(0.0,(sqrt(vx*vx+vy*vy+vz*vz)-0.7)/3.2))
      def f64 hot=heat*(1.0-t)*(1.0-t)
      def f64 a=(0.42+0.50*hot)*read_f(points,o+4)*(1.0-t)*(1.0-t)*low(1.0,0.12+0.6*heat+t*9.0)*near
      def int tint=_rgba(0.90-0.72*hot,0.95-0.40*hot,1.0,a)
      run+=0.5*sqrt(dx*dx+dy*dy+dz*dz)
      def f64 ax=x-cx*half,ay=y-cy*half,az=z-cz*half,bx=x+cx*half,by=y+cy*half,bz=z+cz*half
      if i>0 && c>0.0 && was!=0 {
         _vertex(lx,ly,lz,was,95.0,was_run) _vertex(ax,ay,az,tint,95.0,run) _vertex(bx,by,bz,tint,97.0,run)
         _vertex(lx,ly,lz,was,95.0,was_run) _vertex(bx,by,bz,tint,97.0,run) _vertex(rx,ry,rz,was,97.0,was_run)
      }
      lx=ax ly=ay lz=az rx=bx ry=by rz=bz was=tint was_run=run
   }
}

fn jet(list eye,list at,list dir,f64 power) {
   "The burn under one boot: a short tapered flame and the light round it."
   _open()
   def f64 x=float(at[0]),y=float(at[1]),z=float(at[2]),dx=float(dir[0]),dy=float(dir[1]),dz=float(dir[2])
   def f64 flick=0.92+0.08*_rand(),long=(0.16+0.46*power)*flick
   _streak(eye,x+dx*long,y+dy*long,z+dz*long,x-dx*0.02,y-dy*0.02,z-dz*0.02,0.085+0.055*power,0,_rgba(0.26,0.62,1.0,0.55+0.45*power))
   _card(eye,x+dx*0.03,y+dy*0.03,z+dz*0.03,0.10+0.12*power,3,0,_rgba(0.30,0.66,1.0,(0.22+0.38*power)*flick))
}

;; Glowing edges of a box (centre, rotation, half extents): what the
;; gravity gun will take, or holds when `held`.
fn outline(list eye,list c,list q,list half,list tint,f64 glow,bool held) {
   _open()
   def f64 qx=float(q[0]),qy=float(q[1]),qz=float(q[2]),qw=float(q[3])
   ;; Rotation columns.
   def list ax=[1.0-2.0*(qy*qy+qz*qz),2.0*(qx*qy+qz*qw),2.0*(qx*qz-qy*qw)]
   def list ay=[2.0*(qx*qy-qz*qw),1.0-2.0*(qx*qx+qz*qz),2.0*(qy*qz+qx*qw)]
   def list az=[2.0*(qx*qz+qy*qw),2.0*(qy*qz-qx*qw),1.0-2.0*(qx*qx+qy*qy)]
   def f64 pad=0.012
   def f64 hx=float(half[0])+pad,hy=float(half[1])+pad,hz=float(half[2])+pad
   def int core=_rgba(float(tint[0]),float(tint[1]),float(tint[2]),(held ? 0.95 : 0.70)*glow)
   def int halo=_rgba(float(tint[0]),float(tint[1]),float(tint[2]),(held ? 0.26 : 0.16)*glow)
   def f64 cx=float(c[0]),cy=float(c[1]),cz=float(c[2])
   for e in range(12) {
      ;; Edge e runs along axis e/4; the other two signs come from e%4.
      def int along=e/4
      def f64 s1=e%2==0 ? -1.0 : 1.0,s2=(e/2)%2==0 ? -1.0 : 1.0
      mut f64 x0=cx,y0=cy,z0=cz
      def list ua=along==0 ? ax : (along==1 ? ay : az),ub=along==0 ? ay : ax,uc=along==2 ? ay : az
      def f64 la=along==0 ? hx : (along==1 ? hy : hz),lb=along==0 ? hy : hx,lc=along==2 ? hy : hz
      for k in range(3) {
         def f64 off=float(ub[k])*s1*lb+float(uc[k])*s2*lc
         if k==0 { x0+=off } elif k==1 { y0+=off } else { z0+=off }
      }
      def f64 ex=float(ua[0])*la,ey=float(ua[1])*la,ez=float(ua[2])*la
      _streak(eye,x0-ex,y0-ey,z0-ez,x0+ex,y0+ey,z0+ez,0.034,halo,halo)
      _streak(eye,x0-ex,y0-ey,z0-ez,x0+ex,y0+ey,z0+ez,0.009,core,core)
   }
}

;; Burning gas at the crown: a white core, uneven petals across the bore, a
;; tongue ahead of it, and the warm bloom they throw on the air around them.
;; `beat` runs 0..1 over the bolt cycle. The caller passes the live muzzle,
;; so the fire never leaves the barrel.
fn flash(list eye,list tip,list ahead,list right,list up,f64 power,f64 beat,int shot) {
   if beat>=0.62 { return }
   _open()
   def f64 cool=beat/0.62,heat=(1.0-cool)*(1.0-cool)
   def f64 size=(0.050+0.062*power)*(0.80+0.45*cool)
   def f64 x=float(tip[0]),y=float(tip[1]),z=float(tip[2])
   def f64 fx=float(ahead[0]),fy=float(ahead[1]),fz=float(ahead[2])
   def f64 rx=float(right[0]),ry=float(right[1]),rz=float(right[2])
   def f64 ux=float(up[0]),uy=float(up[1]),uz=float(up[2])
   def f64 roll=float((shot*137)%360)*0.017453293
   def int clear=_rgba(1.0,0.45,0.12,0.0)
   _card(eye,x+fx*size,y+fy*size,z+fz*size,size*7.5,3,0,_rgba(1.0,0.58,0.24,0.34*heat))
   _card(eye,x+fx*size*0.6,y+fy*size*0.6,z+fz*size*0.6,size*2.6,3,0,_rgba(1.0,0.72,0.34,0.80*heat))
   ;; Petals, none the same length, leaning into the direction of fire.
   def int arms=6
   for i in range(arms) {
      def f64 a=roll+6.283185307*(float(i)+0.25*float((shot*7+i*5)%5)/4.0)/float(arms)
      def f64 reach=size*(0.8+1.1*float((shot*31+i*53)%17)/16.0)
      def f64 c=cos(a),s=sin(a),w=size*0.17
      def f64 ox=rx*c+ux*s,oy=ry*c+uy*s,oz=rz*c+uz*s
      def f64 tx=ux*c-rx*s,ty=uy*c-ry*s,tz=uz*c-rz*s
      def int root=_rgba(1.0,0.80,0.42,0.85*heat)
      _vert(x+tx*w,y+ty*w,z+tz*w,root)
      _vert(x+ox*reach+fx*reach*0.6,y+oy*reach+fy*reach*0.6,z+oz*reach+fz*reach*0.6,clear)
      _vert(x-tx*w,y-ty*w,z-tz*w,root)
   }
   ;; Two crossed kites read as one tongue from every side.
   def f64 reach=size*(2.6+2.2*power)*(0.75+0.25*float((shot*13)%9)/8.0)
   for k in range(2) {
      def f64 w=size*0.42
      def f64 sx=(k==0 ? rx : ux)*w,sy=(k==0 ? ry : uy)*w,sz=(k==0 ? rz : uz)*w
      def f64 mx=x+fx*reach*0.30,my=y+fy*reach*0.30,mz=z+fz*reach*0.30
      def int hot=_rgba(1.0,0.93,0.70,0.95*heat),edge=_rgba(1.0,0.58,0.18,0.25*heat)
      for side in [-1.0,1.0] {
         def f64 q=float(side)
         _vert(x,y,z,hot) _vert(mx+sx*q,my+sy*q,mz+sz*q,edge) _vert(mx,my,mz,hot)
         _vert(mx,my,mz,hot) _vert(mx+sx*q,my+sy*q,mz+sz*q,edge) _vert(x+fx*reach,y+fy*reach,z+fz*reach,clear)
      }
   }
   _card(eye,x+fx*size*0.12,y+fy*size*0.12,z+fz*size*0.12,size*1.05,3,0,_rgba(1.0,0.95,0.80,heat))
   ;; Light on the floor under the shooter.
   def f64 drop=y-FLOOR_Y
   if drop>0.05 && drop<2.2 {
      _disc(x+fx*0.35,FLOOR_Y+0.004,z+fz*0.35,1.0,0.0,0.0,0.0,0.0,1.0,0.8+0.7*power,0.0,20,
         _rgba(1.0,0.66,0.32,0.15*heat*(1.0-drop/2.4)),clear)
   }
}

;; A short bright segment that crosses the range in the first frames.
fn tracer(list eye,list tip,list finish,f64 beat) {
   if beat>=0.75 { return }
   _open()
   def f64 dx=float(finish[0])-float(tip[0]),dy=float(finish[1])-float(tip[1]),dz=float(finish[2])-float(tip[2])
   def f64 span=sqrt(dx*dx+dy*dy+dz*dz)
   if span<0.8 { return }
   def f64 head=low(1.0,(1.2+60.0*beat)/span),tail=high(0.0,head-4.5/span)
   def f64 fade=1.0-beat/0.75
   _streak(eye,float(tip[0])+dx*tail,float(tip[1])+dy*tail,float(tip[2])+dz*tail,
      float(tip[0])+dx*head,float(tip[1])+dy*head,float(tip[2])+dz*head,0.012,
      _rgba(1.0,0.70,0.34,0.0),_rgba(1.0,0.92,0.68,0.85*fade))
}

;; A see-through energy beam: a thin bright core inside a wide faint glow.
;; `glow` 0..1 scales the alpha (a punt flashes it brighter).
fn beam(list eye,list a,list b,list tint,f64 glow) {
   _open()
   def f64 r=float(tint[0]),g=float(tint[1]),bl=float(tint[2])
   ;; Equal end colours take the plain see-through path (unequal ones are
   ;; the shader's tracer fade, which hides a long beam).
   def int glow_c=_rgba(r,g,bl,0.14*glow),core_c=_rgba(r*0.5+0.5,g*0.5+0.5,bl*0.5+0.5,0.50*glow)
   ;; The glow starts half a metre out so it does not fan across the lens.
   def f64 dx=float(b[0])-float(a[0]),dy=float(b[1])-float(a[1]),dz=float(b[2])-float(a[2])
   def f64 span=sqrt(dx*dx+dy*dy+dz*dz)
   if span>0.8 {
      def f64 k=0.5/span
      _streak(eye,float(a[0])+dx*k,float(a[1])+dy*k,float(a[2])+dz*k,float(b[0]),float(b[1]),float(b[2]),0.045,glow_c,glow_c)
   }
   _streak(eye,float(a[0]),float(a[1]),float(a[2]),float(b[0]),float(b[1]),float(b[2]),0.012,core_c,core_c)
}

fn gizmo(list eye,list c,f64 r,f64 width,f64 time) {
   "A wire icosahedron: bright edges in front, faint ones behind, a glowing heart."
   _open()
   def f64 cx=float(c[0]),cy=float(c[1]),cz=float(c[2])
   def f64 ex=float(eye[0])-cx,ey=float(eye[1])-cy,ez=float(eye[2])-cz,away=1.0/sqrt(ex*ex+ey*ey+ez*ez+1e-9)
   def f64 ca=cos(time*0.52),sa=sin(time*0.52),cb=cos(0.42),sb=sin(0.42),q=r*(1.0+0.035*sin(time*3.2))
   for i in range(12) {
      def f64 x=read_f(_fx_unit,i*3),y=read_f(_fx_unit,i*3+1),z=read_f(_fx_unit,i*3+2)
      def f64 u=ca*x+sa*z,w=ca*z-sa*x
      write_f(_fx_ball,i*3,u) write_f(_fx_ball,i*3+1,cb*y-sb*w) write_f(_fx_ball,i*3+2,cb*w+sb*y)
   }
   ;; Each four-triangle subdivision stores the original corners at 0, 3, 6.
   for f in range(20) {
      for k in range(3) {
         ;; Faces share every edge the other way round: draw it once.
         def int a=int(read_f(_fx_faces,f*12+3*k)),b=int(read_f(_fx_faces,f*12+3*((k+1)%3)))
         if a>b { continue }
         def f64 ax=read_f(_fx_ball,a),ay=read_f(_fx_ball,a+1),az=read_f(_fx_ball,a+2),bx=read_f(_fx_ball,b),by=read_f(_fx_ball,b+1),bz=read_f(_fx_ball,b+2)
         def f64 face=0.5*away*((ax+bx)*ex+(ay+by)*ey+(az+bz)*ez),near=low(1.0,high(0.0,0.5+0.75*face))
         def int tint=_rgba(1.0,0.66+0.20*near,0.24+0.36*near,0.14+0.82*near*near)
         _streak(eye,cx+ax*q,cy+ay*q,cz+az*q,cx+bx*q,cy+by*q,cz+bz*q,width*(0.55+0.65*near),tint,tint)
      }
   }
   _card(eye,cx,cy,cz,0.32*r,3,0,_rgba(1.0,0.74,0.30,0.95))
}

;; Muzzle: a cone of burning powder, smoke that hangs, and one casing.
;; `power` scales the effect per weapon (pistol < rifle < shotgun).
fn muzzle(list tip,list port,list ahead,list right,list up,f64 power) {
   for i in range(int(7.0+13.0*power)) {
      _throw(0,tip,ahead,right,up,0.30,9.0+15.0*_rand(),0.04+0.08*_rand(),0.005,1.0,0.76+0.2*_rand(),0.36,1.0)
   }
   for i in range(int(4.0+4.0*power)) {
      def f64 gray=0.66+0.10*_rand()
      _throw(1,v.vadd(tip,v.vscale(ahead,0.05+0.07*_rand())),ahead,right,up,0.40,0.5+2.6*_rand(),0.7+0.8*_rand(),
         0.030+0.022*power,gray,gray,gray*1.02,0.15,4.4)
   }
   ;; Gas also leaves the open breech.
   _throw(1,port,right,up,ahead,0.5,0.5+0.4*_rand(),0.45,0.016,0.70,0.70,0.71,0.13,3.4)
   ;; Casings leave the ejection port to the right, slightly up and back.
   def f64 out=2.4+0.9*_rand(),lift=1.9+0.8*_rand(),back=0.3+0.6*_rand()
   def bool short=power<0.6
   _add(2,port[0],port[1],port[2],
      float(right[0])*out+float(up[0])*lift-float(ahead[0])*back,
      float(right[1])*out+float(up[1])*lift-float(ahead[1])*back,
      float(right[2])*out+float(up[2])*lift-float(ahead[2])*back,9.0,short ? 0.0058 : (power<0.9 ? 0.0048 : 0.0060),0.88,0.66,0.30,short ? 0.023 : (power<0.9 ? 0.045 : 0.051))
}

;; Impact: steel rings with bright sparks. The world gives dust, chips and a
;; bullet hole lying on the surface, coloured by what it is made of: grey
;; stone, brown splinters off wood, a few sparks off plate, clods of soil.
fn impact(list p,list normal,list dir,bool steel,f64 room=1.0,str surface="stone") {
   def n=v.vdot(normal,normal)>0.0001 ? v.vunit(normal) : v.vscale(dir,-1.0)
   def basis=_ortho(n)
   def a=basis[0],b=basis[1],at=v.vadd(p,v.vscale(n,0.02))
   def bool plate=!steel && surface=="metal",wood=!steel && surface=="wood",soil=!steel && surface=="soil"
   def int sparks=steel ? 22 : (plate ? 12 : (wood || soil ? 0 : 8))
   for i in range(sparks) {
      _throw(0,p,n,a,b,steel ? 1.4 : 0.9,(steel ? 4.0 : 2.5)+(steel ? 8.0 : 4.0)*_rand(),(steel ? 0.16 : 0.07)+0.26*_rand(),
         steel ? 0.0065 : 0.005,1.0,0.70+0.25*_rand(),0.32,1.0)
   }
   ;; Dust: grey off stone, tan off wood, brown and heavier off soil.
   def f64 dr=wood ? 0.62 : (soil ? 0.46 : 1.0),dg=wood ? 0.50 : (soil ? 0.38 : 0.96),db=wood ? 0.36 : (soil ? 0.28 : 0.90)
   for i in range(steel || plate ? 2 : (soil ? 9 : 7)) {
      def f64 tone=steel || plate ? 0.55 : 0.60+0.10*_rand()
      _throw(3,at,n,a,b,soil ? 0.8 : 0.6,0.4+1.6*_rand(),0.5+0.6*_rand(),steel ? 0.022 : (soil ? 0.040 : 0.034),tone*dr,tone*dg,tone*db,steel ? 0.22 : 0.34,4.2)
   }
   if steel { return }
   ;; Chips: stone flakes, longer wood splinters, dark clods.
   def f64 cr=wood ? 0.58 : (soil ? 0.30 : (plate ? 0.42 : 0.60)),cg=wood ? 0.42 : (soil ? 0.24 : (plate ? 0.42 : 0.58)),cb=wood ? 0.25 : (soil ? 0.18 : (plate ? 0.44 : 0.54))
   for i in range(plate ? 3 : 9) {
      _throw(4,at,n,a,b,0.9,1.2+2.8*_rand(),1.6+1.6*_rand(),(wood ? 0.0040 : 0.0025)+0.0060*_rand()*_rand(),cr,cg,cb,1.0)
   }
   if room<=0.0 { return }
   ;; Project the incoming direction onto the surface. Keep the major axis
   ;; within the area probed for clearance, narrowing the bore at a grazing hit.
   def tangent=v.vmad(dir,n,-v.vdot(dir,n))
   def f64 oblique=low(1.0,v.vdot(tangent,tangent))
   mut list major=oblique>0.0001 ? v.vunit(tangent) : a
   ;; Wood tears along its boards, upright on a wall, whatever the angle.
   if wood && abs(float(n[1]))<0.9 { major=v.vunit([-float(n[1])*float(n[0]),1.0-float(n[1])*float(n[1]),-float(n[1])*float(n[2])]) }
   def minor=v.vscale(v.vcross(n,major),wood ? 1.0 : 1.0-0.42*oblique)
   _open()
   def int o=(_fx_marked<MAX_DECALS ? _fx_marked : _fx_next_mark)*MARK
   if _fx_marked<MAX_DECALS { _fx_marked+=1 } else { _fx_next_mark=(_fx_next_mark+1)%MAX_DECALS }
   for k in range(3) {
      write_f(_fx_marks,o+k,float(p[k])+float(n[k])*0.0012)
      write_f(_fx_marks,o+3+k,float(major[k]))
      write_f(_fx_marks,o+6+k,float(minor[k]))
   }
   write_f(_fx_marks,o+9,0.0) write_f(_fx_marks,o+10,(0.013+0.005*_rand())*low(1.0,room)*(plate ? 0.6 : 1.0)) write_f(_fx_marks,o+11,_rand()*6.283185307)
   write_f(_fx_marks,o+12,wood ? 1.0 : (soil ? 2.0 : (plate ? 3.0 : 0.0)))
}

;; A barrel going off: a rolling fireball of swelling flame puffs, white-hot
;; sparks, torn red steel and a slow grey column of smoke.
fn fog(list p,f64 r,int kind) {
   "One soft puff of a standing cloud, where smoke cannot be marched."
   def f64 a=6.2831853*_rand(),s=r*sqrt(_rand()),tone=kind>0 ? 0.24 : 0.80
   _add(3,float(p[0])+s*cos(a),float(p[1])+(_rand()-0.3)*0.8*r,float(p[2])+s*sin(a),0.12*(_rand()-0.5),0.10,0.12*(_rand()-0.5),1.6,0.30*r,tone,tone,tone+0.02,0.55,1.6)
}

fn stun(list p) {
   "A stun grenade: a white burst and a spray of white sparks, no fire."
   ;; Kind 8 keeps the colour given (kind 5 steps through fire), kind 6 is
   ;; the floor ring, kind 7 white streaks (kind 0 sparks cool to orange).
   _add(8,float(p[0]),float(p[1])+0.1,float(p[2]),0.0,0.3,0.0,0.30,0.45,1.0,1.0,1.0,1.0,3.0)
   _add(8,float(p[0]),float(p[1])+0.1,float(p[2]),0.0,0.0,0.0,0.18,0.25,0.88,0.94,1.0,1.0,5.0)
   _add(6,float(p[0]),float(p[1])-0.18,float(p[2]),0.0,0.0,0.0,0.40,0.30,0.92,0.96,1.0,0.8,9.0)
   def up=[0.0,1.0,0.0],a=[1.0,0.0,0.0],b=[0.0,0.0,1.0]
   for i in range(28) {
      _throw(7,p,up,a,b,2.6,5.0+8.0*_rand(),0.18+0.22*_rand(),0.010,1.0,1.0,1.0,0.95)
   }
}

fn _bead(f64 x,f64 y,f64 z,f64 vx,f64 vy,f64 vz,f64 life,f64 size,f64 level) {
   _add(9,x,y,z,vx,vy,vz,life,size,0.66,0.88,0.94,1.0,level)
}

fn _ripple(f64 x,f64 y,f64 z,f64 size,f64 reach,f64 life,f64 alpha) {
   _add(10,x,y+0.012,z,0.0,0.0,0.0,life,size,0.86,0.97,1.0,alpha,reach)
}

fn splash(list p,f64 power) {
   "A body breaks the surface at p: a crown of beads, a low mist and rings. Power 0 to 1."
   def f64 x=float(p[0]),y=float(p[1]),z=float(p[2])
   def int n=10+int(34.0*power)
   for i in range(n) {
      ;; Two rows: a wide low crown, and a tall jet in the middle.
      def bool jet=i%4==0
      def f64 a=6.283185307*(float(i)+0.7*_rand())/float(n),out=(jet ? 0.4 : 1.5)*(0.7+0.6*_rand())*(0.4+power)
      def f64 up=(jet ? 4.6 : 2.7)*(0.75+0.4*_rand())*(0.35+0.65*power),r=jet ? 0.06 : 0.20+0.10*power
      _bead(x+cos(a)*r,y+0.02,z+sin(a)*r,cos(a)*out,up,sin(a)*out,1.6,(0.010+0.020*_rand())*(0.6+0.6*power),y)
   }
   for i in range(3+int(4.0*power)) {
      _throw(3,[x,y+0.08,z],[0.0,1.0,0.0],[1.0,0.0,0.0],[0.0,0.0,1.0],1.4,0.5+1.2*power*_rand(),0.55+0.4*_rand(),0.07+0.09*power,0.86,0.95,0.98,0.22,3.2)
   }
   for i in range(2+int(1.9*power)) { _ripple(x,y,z,0.10+0.16*float(i),5.0+5.0*power,1.0+0.45*float(i),0.34+0.24*power) }
}

fn wake(list p,list ahead,f64 pace) {
   "One stroke or step through the surface."
   def f64 x=float(p[0]),y=float(p[1]),z=float(p[2]),ax=float(ahead[0]),az=float(ahead[2])
   _ripple(x,y,z,0.16,3.6+2.0*pace,1.3,0.20+0.16*pace)
   for i in range(2+int(5.0*pace)) {
      def f64 side=i%2==0 ? 1.0 : -1.0,k=0.4+0.8*_rand()
      _bead(x+ax*0.25-az*side*0.16,y+0.01,z+az*0.25+ax*side*0.16,(ax*0.9-az*side*k)*(0.5+pace),(0.9+1.1*_rand())*(0.5+0.6*pace),(az*0.9+ax*side*k)*(0.5+pace),1.0,0.006+0.010*_rand(),y)
   }
}

fn bubbles(list p,f64 level,int count,f64 spread) {
   "Air under water, rising until it meets the surface."
   for i in range(count) {
      _add(11,float(p[0])+(_rand()-0.5)*2.0*spread,float(p[1])+(_rand()-0.5)*spread,float(p[2])+(_rand()-0.5)*2.0*spread,
         0.0,0.25+0.4*_rand(),0.0,5.0,0.005+0.013*_rand()*_rand(),0.62,0.90,0.93,1.0,level)
   }
}

fn drip(list p,f64 floor_y) {
   "One drop off a wet body."
   def f64 a=6.283185307*_rand()
   _bead(float(p[0])+0.17*cos(a),float(p[1])+(_rand()-0.5)*0.5,float(p[2])+0.17*sin(a),0.12*cos(a),-0.3,0.12*sin(a),1.0,0.005+0.005*_rand(),floor_y)
}

fn spray(list p,f64 power) {
   "Falling water meets the ground at p."
   def f64 x=float(p[0]),y=float(p[1]),z=float(p[2])
   for i in range(2) {
      def f64 a=6.283185307*_rand(),out=0.8+1.8*_rand()
      _bead(x,y+0.05,z,cos(a)*out,(2.0+2.6*_rand())*power,sin(a)*out,1.4,0.014+0.024*_rand(),y)
   }
   _add(3,x+_rand()-0.5,y+0.25,z+_rand()-0.5,0.8*(_rand()-0.5),0.5,0.8*(_rand()-0.5),1.5+_rand(),0.32*power,0.84,0.93,0.97,0.16,3.4)
}

fn burst(str kind,list p,list normal,int count,list rgba,f64 speed=2.0,f64 life=0.8,f64 size=0.04,f64 spread=1.0,f64 growth=3.0) int {
   "Emit a cone into the shared pool. Returns the number of particles admitted."
   def int band=kind=="dust" ? 3 : (kind=="chip" ? 4 : (kind=="streak" ? 7 : -1))
   if band<0 || p.len!=3 || normal.len!=3 || rgba.len!=4 || v.vdot(normal,normal)<0.00001 ||
   count<1 || speed<0.0 || life<=0.0 || size<=0.0 || spread<0.0 || growth<0.0 { return 0 }
   def n=v.vunit(normal),basis=_ortho(n)
   def int total=min(count,MAX_PARTICLES-_fx_live)
   for i in range(total) {
      _throw(band,p,n,basis[0],basis[1],spread,speed*(0.6+0.4*_rand()),life*(0.7+0.3*_rand()),size,
         float(rgba[0]),float(rgba[1]),float(rgba[2]),float(rgba[3]),growth)
   }
   total
}

fn blast(list p,bool body=false) {
   "With `body` a marched cloud brings the fire and the smoke. Stylized blast: flat cel puffs in stepped colours with outlines, a ground shock ring, speed lines, sparks and red shards."
   def up=[0.0,1.0,0.0],a=[1.0,0.0,0.0],b=[0.0,0.0,1.0]
   ;; Short, hot core and cooler splinters with a longer ballistic arc.
   ;; Shared by the volumetric and stylized explosions.
   for i in range(10) {
      def f64 az=0.62831853*(float(i)+_rand()*0.55),pace=7.0+8.0*_rand()
      def f64 x=cos(az),z=sin(az)
      _add(0,float(p[0])+0.16*x,float(p[1]),float(p[2])+0.16*z,pace*x,1.8+5.4*_rand(),pace*z,
         0.42+0.68*_rand(),0.012,1.0,0.52+0.38*_rand(),0.21,0.96)
   }
   ;; Lagging dust at the foot of the pressure wave.
   for i in range(12) {
      def f64 angle=(float(i)+_rand()*0.7)*0.523598776,speed=5.0+4.0*_rand()
      _add(3,float(p[0])+0.35*cos(angle),float(p[1])-0.32,float(p[2])+0.35*sin(angle),
         speed*cos(angle),0.35+0.7*_rand(),speed*sin(angle),0.7+0.6*_rand(),0.11,0.64,0.54,0.45,0.32,3.8)
   }
   ;; NY_REAL_BLAST=1 brings back the realistic fireball and smoke column.
   if !cmn.env_truthy("NY_REAL_BLAST") {
      _add(6,float(p[0]),float(p[1])-0.42,float(p[2]),0.0,0.0,0.0,0.50,0.35,1.0,0.93,0.62,body ? 0.28 : 0.9,8.0)
      if !body { _add(5,float(p[0]),float(p[1])+0.1,float(p[2]),0.0,0.8,0.0,0.20,0.26,1.0,1.0,1.0,1.0,0.8) }
      for i in range(body ? 0 : 18) {
         ;; Start each puff on a shell round the drum so the ball reads as
         ;; a cluster, not one lump.
         def f64 u=_rand()*6.283185307,h=_rand()*0.7
         _throw(5,[float(p[0])+0.35*cos(u),float(p[1])+h,float(p[2])+0.35*sin(u)],[cos(u)*0.6,1.0,sin(u)*0.6],a,b,0.9,2.4+3.6*_rand(),0.50+0.40*_rand(),0.13+0.13*_rand(),1.0,1.0,1.0,1.0,1.2)
      }
      for i in range(body ? 0 : 9) { _throw(8,[float(p[0]),float(p[1])+0.7,float(p[2])],up,a,b,1.3,2.6+2.4*_rand(),1.5+0.9*_rand(),0.07+0.07*_rand(),0.46,0.42,0.41,1.0,2.3) }
      if body {
         ;; Embers that arc and die, and clods thrown out of the ground.
         for i in range(64) { _throw(0,p,up,a,b,2.6,5.0+13.0*_rand()*_rand(),0.45+0.9*_rand(),0.007+0.006*_rand(),1.0,0.62,0.24,1.0) }
         for i in range(16) {
            def f64 dark=0.6+0.4*_rand()
            _throw(4,p,up,a,b,1.7,4.0+6.0*_rand(),1.8+1.2*_rand(),0.025+0.035*_rand(),0.25*dark,0.21*dark,0.17*dark,1.0)
         }
         return
      }
      for i in range(18) {
         def f64 u=_rand()*6.283185307,h=0.2+_rand()*1.2
         def dir=v.vunit([cos(u),h,sin(u)])
         _add(7,float(p[0])+float(dir[0])*0.7,float(p[1])+float(dir[1])*0.7,float(p[2])+float(dir[2])*0.7,float(dir[0])*(13.0+9.0*_rand()),float(dir[1])*(13.0+9.0*_rand()),float(dir[2])*(13.0+9.0*_rand()),0.22+0.16*_rand(),0.05,1.0,0.92,0.55,1.0)
      }
      for i in range(22) { _throw(0,p,up,a,b,3.0,6.0+10.0*_rand(),0.30+0.45*_rand(),0.010,1.0,0.75,0.35,1.0) }
      for i in range(9) { _throw(4,p,up,a,b,2.4,4.0+6.0*_rand(),2.0+1.4*_rand(),0.045+0.04*_rand(),0.86,0.16,0.10,1.0) }
      return
   }
   for i in range(28) {
      def f64 heat=_rand()
      _throw(1,p,up,a,b,2.2,1.5+4.5*_rand(),0.30+0.45*_rand(),0.22+0.30*_rand(),1.0,0.45+0.40*heat,0.10+0.20*heat*heat,1.0,3.4)
   }
   for i in range(16) {
      def f64 tone=0.20+0.14*_rand()
      _throw(3,[float(p[0]),float(p[1])+0.3,float(p[2])],up,a,b,1.2,0.8+2.2*_rand(),1.8+1.6*_rand(),0.40+0.30*_rand(),tone,tone*0.97,tone*0.94,0.55,5.0)
   }
   for i in range(44) {
      _throw(0,p,up,a,b,3.0,6.0+11.0*_rand(),0.35+0.60*_rand(),0.008,1.0,0.75,0.35,1.0)
   }
   for i in range(14) {
      def f64 dark=0.55+0.45*_rand()
      _throw(4,p,up,a,b,2.4,4.0+6.0*_rand(),2.2+1.6*_rand(),0.035+0.04*_rand(),0.66*dark,0.13*dark,0.09*dark,1.0)
   }
}

;; A burning barrel licks flame from its top, a puff or two a frame.
fn burn(list p,f64 dt) {
   def up=[0.0,1.0,0.0],a=[1.0,0.0,0.0],b=[0.0,0.0,1.0]
   if !cmn.env_truthy("NY_REAL_BLAST") {
      ;; Toon flame: small cel balls that rise, cool and shrink away.
      def f64 rate=dt*16.0
      def int n=_rand()<rate-float(int(rate)) ? int(rate)+1 : int(rate)
      for i in range(n) {
         _throw(5,[float(p[0])+(_rand()-0.5)*0.28,float(p[1]),float(p[2])+(_rand()-0.5)*0.28],up,a,b,0.25,1.0+1.0*_rand(),0.45+0.25*_rand(),0.05+0.04*_rand(),1.0,1.0,1.0,1.0,0.7)
      }
      if _rand()<dt*3.0 { _throw(8,[float(p[0]),float(p[1])+0.45,float(p[2])],up,a,b,0.2,0.7+0.4*_rand(),1.1+0.5*_rand(),0.05,0.46,0.42,0.41,1.0,1.6) }
      return
   }
   def int n=_rand()<dt*40.0-float(int(dt*40.0)) ? int(dt*40.0)+1 : int(dt*40.0)
   for i in range(n) {
      def f64 heat=_rand()
      _throw(1,[float(p[0])+(_rand()-0.5)*0.3,float(p[1]),float(p[2])+(_rand()-0.5)*0.3],up,a,b,0.35,0.9+1.2*_rand(),0.25+0.25*_rand(),0.07+0.07*_rand(),1.0,0.40+0.45*heat,0.08+0.15*heat,0.9,2.2)
   }
   if _rand()<dt*6.0 { _throw(3,[float(p[0]),float(p[1])+0.35,float(p[2])],up,a,b,0.3,0.6+0.5*_rand(),1.2+0.8*_rand(),0.12,0.22,0.21,0.20,0.35,4.0) }
}

fn fountain(f64 time,f64 pressure) {
   "Alternating cross-pool jets. Beads transfer to rings on impact."
   if pressure<=0.0 || _fx_live>MAX_PARTICLES-148 { return }
   def f64 level=plan.LAB_POOL_LEVEL,head=low(1.0,pressure)
   for side in [-1.0,1.0] {
      def f64 pulse=0.5+0.5*side*sin(time*2.35)
      def f64 speed=3.0+head*(1.9+2.7*pulse)
      def f64 x=plan.LAB_POOL_X+side*(plan.LAB_POOL_HX-0.18)
      def f64 z=plan.LAB_POOL_Z-2.6
      ;; The jet itself is one ribbon (_jet). Here: the few drops it sheds,
      ;; and rings, a low crown and mist where it lands.
      def f64 vx= -side*3.45,vz=side*0.52*sin(time*1.35)
      if _rand()<0.55 { _bead(x,0.07,z,vx*(0.97+0.06*_rand()),speed*(0.97+0.06*_rand()),vz+0.22*(_rand()-0.5),1.85,0.008+0.009*_rand(),level) }
      def land=_jet_at(side,time,pressure,_jet_life(side,time,pressure))
      if float(land[3])>0.0 {
         _ripple(float(land[0])+0.10*(_rand()-0.5),level,float(land[2])+0.10*(_rand()-0.5),0.05,5.5,0.95,0.30)
         for i in range(3) { _bead(float(land[0]),level+0.01,float(land[2]),0.35*vx*(_rand()-0.3),0.7+1.1*_rand(),0.9*(_rand()-0.5),0.7,0.006+0.008*_rand(),level) }
         if _rand()<0.35 { _add(1,float(land[0]),level+0.05,float(land[2]),0.12*vx,0.25,0.2*(_rand()-0.5),0.8,0.10,0.90,0.97,1.0,0.20,1.6) }
      }
   }
}

fn _jet_at(f64 side,f64 time,f64 pressure,f64 e) list {
   ;; Water that left the nozzle `e` seconds ago; the last number says it runs.
   def f64 s=time-e,head=low(1.0,pressure),speed=3.0+head*(1.9+2.7*(0.5+0.5*side*sin(s*2.35)))
   [plan.LAB_POOL_X+side*(plan.LAB_POOL_HX-0.18)-side*3.45*e,0.07+speed*e-4.905*e*e,plan.LAB_POOL_Z-2.6+side*0.52*sin(s*1.35)*e,pressure>0.0 ? 1.0 : 0.0]
}

fn _jet_life(f64 side,f64 time,f64 pressure) f64 {
   ;; How long ago the water now meeting the surface left.
   mut f64 a=0.2,b=2.2
   for i in range(12) {
      def f64 m=0.5*(a+b)
      if float(_jet_at(side,time,pressure,m)[1])>plan.LAB_POOL_LEVEL { a=m } else { b=m }
   }
   b
}

fn _jet(list eye,f64 side,f64 time,f64 pressure) {
   def f64 life=_jet_life(side,time,pressure)
   def int c=_rgba(1.0,1.0,1.0,1.0)
   mut list was=_jet_at(side,time,pressure,0.0)
   mut f64 ox=0.0,oy=0.0,oz=0.0
   for i in range(1,41) {
      def f64 e=life*float(i)/40.0
      def now=_jet_at(side,time,pressure,e)
      ;; Across the path and across the line of sight.
      def f64 dx=float(now[0])-float(was[0]),dy=float(now[1])-float(was[1]),dz=float(now[2])-float(was[2])
      def f64 ex=float(eye[0])-float(now[0]),ey=float(eye[1])-float(now[1]),ez=float(eye[2])-float(now[2])
      def f64 nx=dy*ez-dz*ey,ny=dz*ex-dx*ez,nz=dx*ey-dy*ex,n=sqrt(nx*nx+ny*ny+nz*nz)+1e-9,sx=nx/n,sy=ny/n,sz=nz/n
      if i==1 { ox=sx oy=sy oz=sz }
      def f64 q0=float(i-1)/40.0,q1=float(i)/40.0,w0=0.055+0.045*q0,w1=0.055+0.045*q1
      if _fx_verts+6<=MAX_VERTS {
         for k in [0,1,2,0,2,3] {
            def bool far=k>1
            def f64 s=k==0 || k==3 ? -1.0 : 1.0,w=s*(far ? w1 : w0)
            def at=far ? now : was
            def f64 ax=far ? sx : ox,ay=far ? sy : oy,az=far ? sz : oz
            _vertex(float(at[0])+ax*w,float(at[1])+ay*w,float(at[2])+az*w,c,120.0+s,time-life*(far ? q1 : q0),ax,ay,az)
            store32_f32(ptr_add(_fx_mesh,(_fx_verts-1)*gfx.VERTEX_STRIDE),far ? q1 : q0,OFF_U2)
         }
      }
      was=now ox=sx oy=sy oz=sz
   }
}

fn forms(f64 time,bool near=true) {
   "Opposed spiral trails, expanding hoops and a fan of speed lines."
   ;; Decorative shows leave room for gameplay in the shared particle pool.
   if _fx_live>MAX_PARTICLES-144 { return }
   def f64 x=plan.FORMS_X,y=1.14
   def int count=near ? 4 : 2
   for i in range(count) {
      def f64 a=time*5.2+float(i)*6.283185307/float(count)
      def f64 c=cos(a),s=sin(a)
      _add(1,x+plan.JET_STEP+0.29*c,y,plan.FORMS_Z+0.29*s,-0.75*s,6.6,0.75*c,1.05,0.055,
         i%2==0 ? 0.06 : 0.72,0.92,1.0,0.92,0.45)
      _add(7,x-plan.JET_STEP,y,plan.FORMS_Z,2.4*c,5.5+1.6*s,1.7*s,0.63,0.038,1.0,0.57+0.35*s,0.17,0.96)
   }
   _add(12,x,y+0.12,plan.FORMS_Z,0.0,1.65,0.0,0.85,0.12,1.0,0.27,0.78,1.0,2.4)
}

fn showcase(f64 time) {
   "The Effects hall’s three jets (plan.JET_X): vapour, sparks and a swirl."
   if _fx_live>MAX_PARTICLES-144 { return }
   def f64 x0=plan.JET_X,x1=x0+plan.JET_STEP,x2=x1+plan.JET_STEP,z0=plan.JET_Z
   for i in range(4) {
      def f64 a=time*5.0+1.570796*float(i),x=cos(a),z=sin(a)
      _add(1,x0+0.10*x,0.61,z0+0.10*z,0.55*x,4.0,0.55*z,1.25,0.11,0.38,0.86,1.0,0.42)
      _add(0,x1,0.62,z0,0.55*x,5.6+sin(a*2.0),0.55*z,0.75,0.014,1.0,0.66,0.12,0.95)
      _add(3,x2+0.20*x,0.62,z0+0.20*z,-1.1*z,6.0,1.1*x,0.86,0.050,0.87,0.35,1.0,0.92,1.3)
   }
}

fn advance(f64 seconds) {
   "Simulate up to 100 ms in short steps so debris can bounce even on slow frames."
   mut f64 left=low(0.1,seconds)
   while left>0.0000001 && (_fx_live>0 || _fx_marked>0) {
      def f64 step=low(left,1.0/90.0)
      _advance(step)
      left-=step
   }
}

fn _advance(f64 dt) {
   mut int i=0
   while i<_fx_live {
      def int o=i*SLOT
      def f64 age=read_f(_fx_pool,o+7)+dt
      if age>=read_f(_fx_pool,o+8) {
         ;; Swap the last particle in. Order does not matter.
         _fx_live-=1
         if i<_fx_live { for k in range(SLOT) { write_f(_fx_pool,o+k,read_f(_fx_pool,_fx_live*SLOT+k)) } }
         continue
      }
      write_f(_fx_pool,o+7,age)
      def int kind=int(read_f(_fx_pool,o))
      def bool plume=kind==1 || kind==3 || kind==5 || kind==8
      def f64 drag=1.0/(1.0+(plume ? 5.0 : kind==0 ? 2.4 : kind==7 ? 4.0 : (kind==11 ? 3.0 : 0.15))*dt)
      mut f64 vx=read_f(_fx_pool,o+4)*drag,vy=read_f(_fx_pool,o+5)*drag,vz=read_f(_fx_pool,o+6)*drag
      vy+=(plume ? 0.42 : (kind==6 || kind==7 || kind==10 || kind==12 ? 0.0 : (kind==11 ? 2.4 : -9.81)))*dt
      if plume {
         ;; Slow rolling air pulls a puff out of round.
         def f64 seed=read_f(_fx_pool,o+14),px=read_f(_fx_pool,o+1),py=read_f(_fx_pool,o+2),pz=read_f(_fx_pool,o+3)
         vx+=(0.55*sin(py*9.0+seed*3.0+age*2.1)+0.18)*dt
         vz+=0.55*cos(px*8.0+seed*5.0+age*1.7)*dt
         vy+=0.30*sin(pz*7.0+seed+age*2.6)*dt
      }
      if kind==11 {
         ;; Small bubbles wobble on their way up.
         def f64 seed=read_f(_fx_pool,o+14)
         vx+=1.5*sin(age*7.0+seed)*dt vz+=1.5*cos(age*6.1+seed*1.7)*dt
      }
      mut f64 x=read_f(_fx_pool,o+1)+vx*dt,y=read_f(_fx_pool,o+2)+vy*dt,z=read_f(_fx_pool,o+3)+vz*dt
      if (kind==9 && vy<0.0 && y<read_f(_fx_pool,o+15)) || (kind==11 && y>read_f(_fx_pool,o+15)) {
         ;; Back in the water, or at the surface: gone, and a big one leaves a ring.
         def f64 size=read_f(_fx_pool,o+9),level=read_f(_fx_pool,o+15)
         write_f(_fx_pool,o+7,read_f(_fx_pool,o+8))
         if size>0.013 && _fx_live<MAX_PARTICLES-64 { _ripple(x,level,z,size*1.5,4.0,0.55,0.30) }
         i+=1
         continue
      }
      if kind==2 || kind==4 || (kind==0 && age>0.02) {
         def f64 radius=kind==0 ? 0.003 : read_f(_fx_pool,o+9)
         mut bool hit=false
         mut f64 nx=0.0,ny=1.0,nz=0.0
         if _fx_ground {
            if !_fx_query { _fx_query=cast.query() }
            if cast.sphere(_fx_query,_fx_ground,read_f(_fx_pool,o+1),read_f(_fx_pool,o+2),read_f(_fx_pool,o+3),vx*dt,vy*dt,vz*dt,radius) {
               def f64 f=high(0.0,cast.fraction(_fx_query)-0.02)
               nx=cast.normal(_fx_query,0) ny=cast.normal(_fx_query,1) nz=cast.normal(_fx_query,2)
               x=read_f(_fx_pool,o+1)+vx*dt*f+nx*0.0004 y=read_f(_fx_pool,o+2)+vy*dt*f+ny*0.0004 z=read_f(_fx_pool,o+3)+vz*dt*f+nz*0.0004
               hit=true
            }
         } elif y<FLOOR_Y+radius && vy<0.0 { y=FLOOR_Y+radius hit=true }
         if hit {
            def f64 into=vx*nx+vy*ny+vz*nz
            if into<0.0 {
               def f64 strike=-into
               ;; Brass rings and hops, stone thuds, sparks skitter.
               def f64 bounce=strike<0.25 ? 0.0 : (kind==2 ? 0.34+0.24*_rand() : (kind==0 ? 0.30 : 0.24)),grip=kind==2 ? 0.86 : (kind==0 ? 0.85 : 0.62)
               vx=(vx-nx*into)*grip-nx*into*bounce
               vy=(vy-ny*into)*grip-ny*into*bounce
               vz=(vz-nz*into)*grip-nz*into*bounce
               if kind==2 && strike>0.45 {
                  _fx_bounced+=1
                  if strike>_fx_struck { _fx_struck=strike }
                  ;; An uneven landing kicks the tube sideways.
                  vx+=(_rand()-0.5)*strike*0.42 vz+=(_rand()-0.5)*strike*0.42
                  ;; It comes off the floor on its rim, at a new angle.
                  write_f(_fx_pool,o+15,read_f(_fx_pool,o+15)+(_rand()-0.5)*2.4)
               }
               if ny>0.7 {
                  ;; On the floor a tube lies down and rolls to a stop.
                  def f64 lie=exp(-dt*(strike<0.5 ? 26.0 : 4.0))
                  write_f(_fx_pool,o+15,read_f(_fx_pool,o+15)*lie)
                  if kind==2 && strike<0.5 {
                     ;; Lying down it can only roll across its own axis: turn
                     ;; that way and lose little speed until it does.
                     def f64 run=sqrt(vx*vx+vz*vz)
                     if run>0.05 {
                        def f64 a=read_f(_fx_pool,o+14),along=vx*cos(a)+vz*sin(a),slow=exp(-5.0*dt)
                        def f64 ax=along*cos(a),az=along*sin(a),keep=exp(-0.9*dt)
                        vx=ax*slow+(vx-ax)*keep vz=az*slow+(vz-az)*keep
                        write_f(_fx_pool,o+14,a+dt*2.2*along)
                     }
                  }
               }
            }
         }
      }
      write_f(_fx_pool,o+4,vx) write_f(_fx_pool,o+5,vy) write_f(_fx_pool,o+6,vz)
      write_f(_fx_pool,o+1,x) write_f(_fx_pool,o+2,y) write_f(_fx_pool,o+3,z)
      if kind==2 || kind==4 {
         def f64 speed=sqrt(vx*vx+vy*vy+vz*vz)
         if speed>0.06 {
            ;; Rolling brass keeps its heading; in the air it tumbles.
            if kind==4 || abs(vy)>0.12 { write_f(_fx_pool,o+14,read_f(_fx_pool,o+14)+dt*low(24.0,5.5*speed)) }
            if speed>0.6 { write_f(_fx_pool,o+15,read_f(_fx_pool,o+15)+dt*low(31.0,8.0*speed)) }
         }
      }
      i+=1
   }
   mut bool pending=false
   for k in range(_fx_marked) {
      def f64 age=read_f(_fx_marks,k*MARK+9)+dt
      write_f(_fx_marks,k*MARK+9,age)
      if age<DECAL_LIFE { pending=true }
   }
   if !pending { _fx_marked=0 _fx_next_mark=0 }
}

fn _chip(int k,f64 spin) f64 {
   "0..1 for corner k of a hole's outline: neighbours do not follow each other, so the edge breaks in facets."
   def f64 q=sin(float(k)*12.9898+spin*78.233)*43758.5453
   abs(q-float(int(q)))
}

;; Tapered slivers from the rim: hairline cracks in stone, splits along the
;; grain in wood. [a, b] is the surface plane, `along` keeps them near a.
fn _slivers(f64 x,f64 y,f64 z,f64 ax,f64 ay,f64 az,f64 bx,f64 by,f64 bz,f64 r,f64 spin,int count,f64 inner,f64 reach,f64 width,bool along,int root,int tip) {
   if _fx_verts+count*3>MAX_VERTS { return }
   for k in range(count) {
      def f64 q=_chip(k+31,spin)
      def f64 angle=along ? (k%2==0 ? 0.0 : 3.14159265)+(q-0.5)*0.75 : spin+6.283185307*(float(k)+0.7*q)/float(count)
      def f64 c=cos(angle),s=sin(angle),len=r*(inner+(reach-inner)*(0.45+0.55*_chip(k+57,spin))),half=r*width
      def f64 ux=ax*c+bx*s,uy=ay*c+by*s,uz=az*c+bz*s,wx=bx*c-ax*s,wy=by*c-ay*s,wz=bz*c-az*s
      def f64 i0=r*inner
      _vert(x+ux*i0+wx*half,y+uy*i0+wy*half,z+uz*i0+wz*half,root)
      _vert(x+ux*len,y+uy*len,z+uz*len,tip)
      _vert(x+ux*i0-wx*half,y+uy*i0-wy*half,z+uz*i0-wz*half,root)
   }
}

;; What a hole is made of, per material: opening, lip width and height,
;; bore radius and crater depth in bore radii, jaggedness, stretch along the
;; grain, lip and wall tint, roughness.
def list HOLE_STONE=[1.45,2.25,0.34,0.62,1.15,0.30,1.0,0.66,0.63,0.58,0.46,0.44,0.41,1.0]
def list HOLE_WOOD=[0.95,1.75,0.42,0.55,0.90,0.42,1.55,0.72,0.54,0.33,0.34,0.22,0.12,1.0]
def list HOLE_SOIL=[1.40,2.30,0.40,0.70,1.30,0.38,1.0,0.36,0.29,0.21,0.22,0.17,0.12,1.0]
def list HOLE_METAL=[1.05,1.60,0.46,0.70,0.55,0.07,1.0,0.74,0.76,0.80,0.40,0.41,0.44,0.22]
mut ptr _rim=0

fn _facet(f64 ax,f64 ay,f64 az,f64 bx,f64 by,f64 bz,f64 cx,f64 cy,f64 cz,f64 nx,f64 ny,f64 nz,int color,f64 rough) {
   def f64 l=sqrt(nx*nx+ny*ny+nz*nz)+1e-12
   _vertex(ax,ay,az,color,16.0,rough,nx/l,ny/l,nz/l)
   _vertex(bx,by,bz,color,16.0,rough,nx/l,ny/l,nz/l)
   _vertex(cx,cy,cz,color,16.0,rough,nx/l,ny/l,nz/l)
}

;; One bullet hole, with real relief. The torn lip stands off the surface;
;; the crater and the bore lie behind it, and since a mark cannot cut the
;; wall, each inner corner is drawn where the eye's line to its true depth
;; crosses the surface. Walking past, the far wall of the hole opens and
;; the near one closes, as in a real one.
fn _hole(list eye,f64 x,f64 y,f64 z,f64 ax,f64 ay,f64 az,f64 bx,f64 by,f64 bz,f64 r,f64 spin,int sides,f64 fade,int material) {
   if _fx_verts+sides*42>MAX_VERTS { return }
   if !_rim { _rim=malloc(25*8*8) }
   if !_rim { return }
   def list m=material==1 ? HOLE_WOOD : (material==2 ? HOLE_SOIL : (material==3 ? HOLE_METAL : HOLE_STONE))
   def f64 open_r=float(m[0]),lip_r=float(m[1]),lip_h=float(m[2])*r,bore=float(m[3]),deep=float(m[4])*r,jag=float(m[5]),grain=float(m[6]),rough=float(m[13])
   def f64 lr=float(m[7]),lg=float(m[8]),lb=float(m[9]),wr=float(m[10]),wg=float(m[11]),wb=float(m[12])
   ;; Surface normal towards the eye, and the eye in surface coordinates.
   mut f64 nx=ay*bz-az*by,ny=az*bx-ax*bz,nz=ax*by-ay*bx
   def f64 nl=sqrt(nx*nx+ny*ny+nz*nz)+1e-12
   nx/=nl ny/=nl nz/=nl
   def f64 dx=float(eye[0])-x,dy=float(eye[1])-y,dz=float(eye[2])-z
   mut f64 eh=dx*nx+dy*ny+dz*nz
   if eh<0.0 { eh=-eh nx=-nx ny=-ny nz=-nz }
   eh=high(eh,0.02)
   def f64 ea=(dx*ax+dy*ay+dz*az)/(ax*ax+ay*ay+az*az+1e-12),eb=(dx*bx+dy*by+dz*bz)/(bx*bx+by*by+bz*bz+1e-12)
   def f64 k1=eh/(eh+deep),far=deep+5.0*r,k2=eh/(eh+far)
   for i in range(sides+1) {
      def int q=i%sides
      def f64 angle=spin+6.283185307*float(q)/float(sides),c=cos(angle),s=sin(angle)
      def f64 j0=1.0+jag*(2.0*_chip(q,spin)-1.0),j1=1.0+jag*(2.0*_chip(q+19,spin)-1.0),j2=0.35+1.3*_chip(q+41,spin)
      def f64 edge=r*open_r*j0,out=r*lip_r*j1
      ;; The crater's floor and the bore's end, seen through the opening.
      mut f64 p1=r*bore*c*grain*k1+ea*(1.0-k1),q1=r*bore*s*k1+eb*(1.0-k1)
      mut f64 p2=r*bore*0.9*c*grain*k2+ea*(1.0-k2),q2=r*bore*0.9*s*k2+eb*(1.0-k2)
      def f64 l1=sqrt(p1*p1/(grain*grain)+q1*q1),l2=sqrt(p2*p2/(grain*grain)+q2*q2),lim=r*open_r*(1.0-jag)*0.98
      if l1>lim { p1*=lim/l1 q1*=lim/l1 }
      if l2>lim*0.97 { p2*=lim*0.97/l2 q2*=lim*0.97/l2 }
      def int o=i*8
      write_f(_rim,o,edge*c*grain) write_f(_rim,o+1,edge*s)
      write_f(_rim,o+2,out*c*grain) write_f(_rim,o+3,out*s)
      write_f(_rim,o+4,p1) write_f(_rim,o+5,q1)
      write_f(_rim,o+6,p2) write_f(_rim,o+7,q2)
      if i==0 { continue }
      def int h=o-8
      ;; Lip: crest between the opening and the outer edge, a facet a side.
      def f64 ca0=read_f(_rim,h)*0.62+read_f(_rim,h+2)*0.38,cb0=read_f(_rim,h+1)*0.62+read_f(_rim,h+3)*0.38
      def f64 ca1=edge*c*grain*0.62+out*c*grain*0.38,cb1=edge*s*0.62+out*s*0.38
      def f64 h0=lip_h*(0.35+1.3*_chip(i-1+41,spin)),h1=lip_h*j2
      _lip(x,y,z,ax,ay,az,bx,by,bz,nx,ny,nz,read_f(_rim,h+2),read_f(_rim,h+3),0.0,read_f(_rim,o+2),read_f(_rim,o+3),0.0,ca1,cb1,h1,ca0,cb0,h0,
         _rgba(lr,lg,lb,fade),rough,1.0)
      _lip(x,y,z,ax,ay,az,bx,by,bz,nx,ny,nz,ca0,cb0,h0,ca1,cb1,h1,read_f(_rim,o),read_f(_rim,o+1),0.0,read_f(_rim,h),read_f(_rim,h+1),0.0,
         _rgba(lr*0.86,lg*0.85,lb*0.84,fade),rough,-1.0)
      ;; Crater wall, lit as the slope it stands for, then the dark bore.
      def f64 slope=(open_r-bore)/float(m[4]),mc=0.5*(c+cos(spin+6.283185307*float(i-1)/float(sides))),ms=0.5*(s+sin(spin+6.283185307*float(i-1)/float(sides)))
      def f64 fx=nx*slope-(ax*mc+bx*ms),fy=ny*slope-(ay*mc+by*ms),fz=nz*slope-(az*mc+bz*ms),dim=0.80+0.35*_chip(q+73,spin)
      def int wall=_rgba(wr*dim,wg*dim,wb*dim,fade),dark=_rgba(wr*0.16,wg*0.15,wb*0.15,fade),black=_rgba(0.012,0.011,0.011,fade)
      _pit(x,y,z,ax,ay,az,bx,by,bz,h,o,0,4,fx,fy,fz,wall,rough)
      _pit(x,y,z,ax,ay,az,bx,by,bz,h,o,4,6,fx,fy,fz,dark,1.0)
      def f64 ua=read_f(_rim,h+6),ub=read_f(_rim,h+7),va=read_f(_rim,o+6),vb=read_f(_rim,o+7)
      def f64 za=ea*(1.0-k2),zb=eb*(1.0-k2),zl=sqrt(za*za/(grain*grain)+zb*zb),zs=zl>lim*0.9 ? lim*0.9/zl : 1.0
      _vert(x+ax*za*zs+bx*zb*zs,y+ay*za*zs+by*zb*zs,z+az*za*zs+bz*zb*zs,black)
      _vert(x+ax*ua+bx*ub,y+ay*ua+by*ub,z+az*ua+bz*ub,black)
      _vert(x+ax*va+bx*vb,y+ay*va+by*vb,z+az*va+bz*vb,black)
   }
}

fn _lip(f64 x,f64 y,f64 z,f64 ax,f64 ay,f64 az,f64 bx,f64 by,f64 bz,f64 nx,f64 ny,f64 nz,
   f64 a0,f64 b0,f64 h0,f64 a1,f64 b1,f64 h1,f64 a2,f64 b2,f64 h2,f64 a3,f64 b3,f64 h3,int color,f64 rough,f64 side) {
   "A quad given as surface coordinates and heights, with its own face normal."
   def f64 x0=x+ax*a0+bx*b0+nx*h0,y0=y+ay*a0+by*b0+ny*h0,z0=z+az*a0+bz*b0+nz*h0
   def f64 x1=x+ax*a1+bx*b1+nx*h1,y1=y+ay*a1+by*b1+ny*h1,z1=z+az*a1+bz*b1+nz*h1
   def f64 x2=x+ax*a2+bx*b2+nx*h2,y2=y+ay*a2+by*b2+ny*h2,z2=z+az*a2+bz*b2+nz*h2
   def f64 x3=x+ax*a3+bx*b3+nx*h3,y3=y+ay*a3+by*b3+ny*h3,z3=z+az*a3+bz*b3+nz*h3
   def f64 ex=x2-x0,ey=y2-y0,ez=z2-z0,gx=x3-x1,gy=y3-y1,gz=z3-z1
   mut f64 mx=ey*gz-ez*gy,my=ez*gx-ex*gz,mz=ex*gy-ey*gx
   if mx*nx+my*ny+mz*nz<0.0 { mx=-mx my=-my mz=-mz }
   _facet(x0,y0,z0,x1,y1,z1,x2,y2,z2,mx,my,mz,color,rough)
   _facet(x0,y0,z0,x2,y2,z2,x3,y3,z3,mx,my,mz,color,rough)
}

fn _pit(f64 x,f64 y,f64 z,f64 ax,f64 ay,f64 az,f64 bx,f64 by,f64 bz,int h,int o,int from,int to,f64 fx,f64 fy,f64 fz,int color,f64 rough) {
   "A band of the hole's inside between two stored rings, flat on the surface but lit by the normal given."
   def f64 a0=read_f(_rim,h+from),b0=read_f(_rim,h+from+1),a1=read_f(_rim,o+from),b1=read_f(_rim,o+from+1)
   def f64 a2=read_f(_rim,o+to),b2=read_f(_rim,o+to+1),a3=read_f(_rim,h+to),b3=read_f(_rim,h+to+1)
   def f64 x0=x+ax*a0+bx*b0,y0=y+ay*a0+by*b0,z0=z+az*a0+bz*b0,x1=x+ax*a1+bx*b1,y1=y+ay*a1+by*b1,z1=z+az*a1+bz*b1
   def f64 x2=x+ax*a2+bx*b2,y2=y+ay*a2+by*b2,z2=z+az*a2+bz*b2,x3=x+ax*a3+bx*b3,y3=y+ay*a3+by*b3,z3=z+az*a3+bz*b3
   _facet(x0,y0,z0,x1,y1,z1,x2,y2,z2,fx,fy,fz,color,rough)
   _facet(x0,y0,z0,x2,y2,z2,x3,y3,z3,fx,fy,fz,color,rough)
}

;; What lies flat round a hole: soot, hairline cracks in stone, splits in
;; wood, a dent's shade in plate. Drawn first, under the relief.
fn _scar(f64 x,f64 y,f64 z,f64 ax,f64 ay,f64 az,f64 bx,f64 by,f64 bz,f64 r,f64 spin,int sides,f64 fade,int material) {
   if material==1 {
      _slivers(x,y,z,ax,ay,az,bx,by,bz,r,spin,8,1.1,4.2,0.26,true,_rgba(0.72,0.54,0.33,0.95*fade),_rgba(0.62,0.45,0.27,0.10*fade))
      _slivers(x,y,z,ax,ay,az,bx,by,bz,r,spin+2.1,4,1.0,3.4,0.11,true,_rgba(0.06,0.035,0.02,0.95*fade),_rgba(0.10,0.06,0.03,0.0))
   } elif material==3 { _ring(x,y,z,ax,ay,az,bx,by,bz,r*1.3,r*3.0,0.06,spin,sides,0.10,0.0,0.45*fade,0.0,3) }
   else {
      _ring(x,y,z,ax,ay,az,bx,by,bz,r*1.6,r*(material==2 ? 3.4 : 4.4),0.25,spin,sides,material==2 ? 0.16 : 0.24,0.0,0.36*fade,0.0,material)
      if material==0 { _slivers(x,y,z,ax,ay,az,bx,by,bz,r,spin,5,1.8,5.6,0.12,false,_rgba(0.10,0.095,0.09,0.85*fade),_rgba(0.16,0.15,0.14,0.0)) }
   }
}

;; Ring with a broken outline. `lit` tips the shade across the ring, so the
;; crater reads as a dent under light from above.
fn _ring(f64 x,f64 y,f64 z,f64 ax,f64 ay,f64 az,f64 bx,f64 by,f64 bz,f64 inner,f64 outer,f64 rough,f64 spin,int sides,f64 tone,f64 lit,f64 alpha0,f64 alpha1,int material) {
   if _fx_verts+sides*6>MAX_VERTS { return }
   mut f64 cx=0.0,cy=0.0,cz=0.0,dx=0.0,dy=0.0,dz=0.0
   def f64 green=material==1 ? 0.71 : (material==2 ? 0.82 : (material==3 ? 1.05 : 0.97))
   def f64 blue=material==1 ? 0.43 : (material==2 ? 0.60 : (material==3 ? 1.14 : 0.92))
   mut int near=0,far=0
   for i in range(sides+1) {
      def f64 k=float(i%sides),angle=spin+6.283185307*k/float(sides)
      def f64 bump=1.0+rough*(2.0*_chip(i%sides,spin)-1.0)
      def f64 c=cos(angle),s=sin(angle)
      def f64 ux=ax*c+bx*s,uy=ay*c+by*s,uz=az*c+bz*s
      def f64 shade=tone*(1.0-lit*(0.30*ux+0.85*uy+0.25*uz))
      def f64 gx=x+ux*inner,gy=y+uy*inner,gz=z+uz*inner
      def f64 hx=x+ux*outer*bump,hy=y+uy*outer*bump,hz=z+uz*outer*bump
      def int p=_rgba(shade,shade*green,shade*blue,alpha0),q=_rgba(shade,shade*green,shade*blue,alpha1)
      if i>0 {
         _vert(cx,cy,cz,near) _vert(dx,dy,dz,far) _vert(hx,hy,hz,q)
         _vert(cx,cy,cz,near) _vert(hx,hy,hz,q) _vert(gx,gy,gz,p)
      }
      cx=gx cy=gy cz=gz dx=hx dy=hy dz=hz near=p far=q
   }
}

fn _marks_mesh(list eye) {
   def f64 ex=float(eye[0]),ey=float(eye[1]),ez=float(eye[2])
   for i in range(_fx_marked) {
      def int o=i*MARK
      def f64 age=read_f(_fx_marks,o+9)
      if age>=DECAL_LIFE { continue }
      def f64 fade=age>DECAL_LIFE-2.0 ? (DECAL_LIFE-age)*0.5 : 1.0
      mut f64 x=read_f(_fx_marks,o),y=read_f(_fx_marks,o+1),z=read_f(_fx_marks,o+2)
      def f64 ax=read_f(_fx_marks,o+3),ay=read_f(_fx_marks,o+4),az=read_f(_fx_marks,o+5)
      def f64 bx=read_f(_fx_marks,o+6),by=read_f(_fx_marks,o+7),bz=read_f(_fx_marks,o+8)
      ;; Move toward the eye in proportion to distance. The mark covers the
      ;; same pixels and stays clear of the wall's depth when far away.
      x+=(ex-x)*0.0012 y+=(ey-y)*0.0012 z+=(ez-z)*0.0012
      def f64 r=read_f(_fx_marks,o+10),spin=read_f(_fx_marks,o+11)
      ;; The soot ring reaches 3.8 r (plus its 30% bump): off screen, skip it.
      def f64 reach=r*6.0
      if !gfx.world_box_visible(x,y,z,reach,reach,reach) { continue }
      ;; Leave room in the shared vertex buffer for the live particles.
      def f64 dist2=(ex-x)*(ex-x)+(ey-y)*(ey-y)+(ez-z)*(ez-z)
      def int sides=dist2>100.0 ? 7 : (_fx_marked>40 ? 9 : 14)
      def int material=int(read_f(_fx_marks,o+12))
      _scar(x,y,z,ax,ay,az,bx,by,bz,r,spin,sides,fade,material)
      _hole(eye,x,y,z,ax,ay,az,bx,by,bz,r,spin,sides,fade,material)
   }
}

fn _is_solid(int kind) bool { kind==5 || kind==8 || kind==2 || kind==4 }

fn _particle_mesh(list eye,bool solid) {
   if solid {
      for i in range(_fx_live) { if _is_solid(int(read_f(_fx_pool,i*SLOT))) { _particle(eye,i) } }
      return
   }
   ;; Whatever is further must be painted first. Bands widen with distance.
   for k in range(BANDS) { store32(_fx_band,-1,4*k) }
   for i in range(_fx_live) {
      def int o=i*SLOT
      if _is_solid(int(read_f(_fx_pool,o))) { continue }
      def f64 dx=read_f(_fx_pool,o+1)-float(eye[0]),dy=read_f(_fx_pool,o+2)-float(eye[1]),dz=read_f(_fx_pool,o+3)-float(eye[2])
      def f64 far=sqrt(dx*dx+dy*dy+dz*dz)
      def int k=int(low(float(BANDS-1),far<8.0 ? far*6.0 : 48.0+(far-8.0)*0.75))
      store32(_fx_link,load32(_fx_band,4*k),4*i)
      store32(_fx_band,i,4*k)
   }
   mut int k=BANDS-1
   while k>=0 {
      mut int i=load32(_fx_band,4*k)
      while i>=0 && i<MAX_PARTICLES { _particle(eye,i) i=load32(_fx_link,4*i) }
      k-=1
   }
}

fn _particle(list eye,int i) {
   def int o=i*SLOT
   def int kind=int(read_f(_fx_pool,o))
   def f64 t=read_f(_fx_pool,o+7)/read_f(_fx_pool,o+8)
   def f64 x=read_f(_fx_pool,o+1),y=read_f(_fx_pool,o+2),z=read_f(_fx_pool,o+3),size=read_f(_fx_pool,o+9)
   def f64 r=read_f(_fx_pool,o+10),g=read_f(_fx_pool,o+11),b=read_f(_fx_pool,o+12),a=read_f(_fx_pool,o+13)
   def f64 spin=read_f(_fx_pool,o+14)
   if kind==5 || kind==8 {
      ;; Cel puff: swells fast, holds, then shrinks away instead of
      ;; fading. Fire steps through a fixed palette; smoke stays one grey.
      def f64 rise=low(1.0,t*(kind==5 ? 3.2 : 1.6))
      def f64 swell=1.0+read_f(_fx_pool,o+15)*(1.0-(1.0-rise)*(1.0-rise)*(1.0-rise))
      def f64 pop=t<0.55 ? 1.0 : 1.0-((t-0.55)/0.45)*((t-0.55)/0.45)
      def f64 rad=size*swell*pop
      mut f64 cr=r,cg=g,cb=b
      if kind==5 {
         if t<0.14 { cr=1.0 cg=0.97 cb=0.78 }
         elif t<0.32 { cr=1.0 cg=0.80 cb=0.18 }
         elif t<0.52 { cr=1.0 cg=0.47 cb=0.10 }
         elif t<0.72 { cr=0.86 cg=0.19 cb=0.09 }
         else { cr=0.30 cg=0.27 cb=0.29 }
      }
      ;; Shadows lean warm on fire and cool on smoke.
      def int hi=_rgba(low(1.0,cr*1.08+0.16),low(1.0,cg*1.08+0.16),low(1.0,cb*1.05+0.14),1.0)
      def int shade=kind==5 ? _rgba(cr*0.78,cg*0.50,cb*0.45,1.0) : _rgba(cr*0.62,cg*0.64,cb*0.78,1.0)
      _ball(x,y,z,rad,spin,hi,_rgba(cr,cg,cb,1.0),shade)
   } elif kind==6 || kind==12 {
      ;; Ground shocks and upright pulse hoops share one strip. Carry
      ;; each edge forward so adjacent segments meet exactly.
      def f64 out=size*(1.0+read_f(_fx_pool,o+15)*sqrt(t))
      def f64 inner=out*(0.80+0.17*t)
      def int c=_rgba(r,g,b,a*(1.0-t))
      def int n=kind==6 ? 40 : 16
      if _fx_verts+6*n>MAX_VERTS { return }
      mut f64 u=1.0,v0=0.0,w=0.0
      for q in range(1,n+1) {
         def f64 angle=6.283185307*float(q%n)/float(n)
         def f64 cu=cos(angle),sv=sin(angle)
         def f64 cv=kind==6 ? 0.0 : -sv,cw=kind==6 ? sv : 0.0
         _vert(x+u*inner,y+v0*inner,z+w*inner,c)
         _vert(x+u*out,y+v0*out,z+w*out,c)
         _vert(x+cu*out,y+cv*out,z+cw*out,c)
         _vert(x+u*inner,y+v0*inner,z+w*inner,c)
         _vert(x+cu*out,y+cv*out,z+cw*out,c)
         _vert(x+cu*inner,y+cv*inner,z+cw*inner,c)
         u=cu v0=cv w=cw
      }
   } elif kind==9 || kind==11 {
      ;; A bead of water, drawn out along its flight; a bubble stays round.
      ;; Flat tones with a bright crown, like every other puff here.
      def f64 vx=read_f(_fx_pool,o+4),vy=read_f(_fx_pool,o+5),vz=read_f(_fx_pool,o+6)
      def f64 rad=size*low(1.0,(1.0-t)*5.0)*low(1.0,0.4+t*20.0)
      ;; Subpixel beads use a single billboard. Keep a short ballistic
      ;; streak and faceted highlights only where the eye resolves them.
      def f64 dx=x-float(eye[0]),dy=y-float(eye[1]),dz=z-float(eye[2])
      def f64 d2=dx*dx+dy*dy+dz*dz
      if d2>rad*rad*4000000.0 { return }
      def bool close=d2<rad*rad*180000.0
      if close && kind==9 && vx*vx+vy*vy+vz*vz>1.2 {
         def int c=_rgba(0.72,0.92,0.97,0.75)
         _streak(eye,x-vx*0.022,y-vy*0.022,z-vz*0.022,x,y,z,rad*1.5,0,c)
      }
      if close && rad>0.006 { _ball(x,y,z,rad,spin,_rgba(1.0,1.0,1.0,0.95),_rgba(r,g,b,kind==11 ? 0.45 : 0.85),_rgba(0.24,0.56,0.68,kind==11 ? 0.35 : 0.85)) }
      else { _card(eye,x,y,z,rad*1.6,3,0,_rgba(0.80,0.95,1.0,0.9)) }
   } elif kind==10 {
      ;; A ring on the surface: thin, slowing as it widens, gone at the end.
      def f64 out=size*(1.0+read_f(_fx_pool,o+15)*(1.0-(1.0-t)*(1.0-t))),thin=0.004+0.030*low(1.0,out)*(1.0-t)
      def int c=_rgba(r,g,b,a*(1.0-t)*(1.0-t)),clear=_rgba(r,g,b,0.0)
      def int n=out>0.5 ? 32 : 16
      mut f64 c0=1.0,s0=0.0
      for q in range(n) {
         def f64 u1=6.283185307*float(q+1)/float(n),c1=cos(u1),s1=sin(u1)
         for k in range(2) {
            def f64 i0=k==0 ? out-thin*2.2 : out,o0=k==0 ? out : out+thin
            def int ci=k==0 ? clear : c,co=k==0 ? c : clear
            _vert(x+c0*i0,y,z+s0*i0,ci) _vert(x+c0*o0,y,z+s0*o0,co) _vert(x+c1*o0,y,z+s1*o0,co)
            _vert(x+c0*i0,y,z+s0*i0,ci) _vert(x+c1*o0,y,z+s1*o0,co) _vert(x+c1*i0,y,z+s1*i0,ci)
         }
         c0=c1 s0=s1
      }
   } elif kind==7 {
      ;; Speed line: long and thin, shrinking to nothing.
      def f64 back=0.05*(1.0-t)
      def int c=_rgba(r,g,b,a*(1.0-t*t))
      _streak(eye,x-read_f(_fx_pool,o+4)*back,y-read_f(_fx_pool,o+5)*back,z-read_f(_fx_pool,o+6)*back,x,y,z,size*(1.0-t),c,c)
   } elif kind==1 || kind==3 {
      ;; Smoke swells fast, then thins while it drifts.
      def f64 swell=1.0+read_f(_fx_pool,o+15)*(1.0-(1.0-t)*(1.0-t))
      def f64 body=a*2.1*(1.0-t)*(1.0-t)*low(1.0,t*14.0)
      _card(eye,x,y,z,size*swell*1.25,1,int(spin*9.0),_rgba(r,g,b,body))
   } elif kind==0 {
      ;; Iron cools from white through orange to dull red.
      def f64 heat=1.0-t,back=0.020
      _streak(eye,x-read_f(_fx_pool,o+4)*back,y-read_f(_fx_pool,o+5)*back,z-read_f(_fx_pool,o+6)*back,x,y,z,size*(0.9+0.8*heat),
         0,_rgba(1.0,0.30+0.52*heat,0.06+0.36*heat*heat,low(1.0,0.35+1.2*heat)))
   } elif kind==2 {
      ;; Shrink away only at the very end; brass on the floor is part of the scene.
      def f64 fade=t>0.94 ? (1.0-t)/0.06 : 1.0
      _brass(x,y,z,spin,read_f(_fx_pool,o+15),size*fade,a*fade,_rgba(r,g,b,1.0))
   } else {
      _shard(x,y,z,spin,read_f(_fx_pool,o+15),size*(t>0.85 ? (1.0-t)/0.15 : 1.0),_rgba(r,g,b,1.0))
   }
}

fn solids(list eye) {
   "The solid pieces, written with depth. Call it before glass and smoke."
   if _fx_live==0 { return }
   def ptr queued=_fx_mesh
   def int count=_fx_verts
   _fx_mesh=_fx_solid _fx_verts=0
   _particle_mesh(eye,true)
   if _fx_verts>2 { gfx.draw_effect_vertices(_fx_mesh,_fx_verts-_fx_verts%3,true) }
   _fx_mesh=queued _fx_verts=count
}

;; Draws and advances the effects. `eye` orients smoke toward the camera.
fn basin(f64 t,list eye,f64 pressure=0.0) {
   "The surface of the lab pool: ripples, sky and glints per pixel (band 14 of lit.frag). Before smoke and sparks, which hang over it."
   _open()
   def int first=_fx_verts
   if first+6>MAX_VERTS { return }
   def f64 y=plan.LAB_POOL_LEVEL+0.004,hx=plan.LAB_POOL_HX,hz=plan.LAB_POOL_HZ,x=plan.LAB_POOL_X,z=plan.LAB_POOL_Z
   def int c=_rgba(0.16,0.50,0.60,0.20)
   for k in [0,1,2,0,2,3] {
      def f64 sx=k==0 || k==3 ? -hx : hx,sz=k<2 ? -hz : hz
      _vertex(x+sx,y,z+sz,c,112.0+0.5*sx,sz)
      store32_f32(ptr_add(_fx_mesh,(_fx_verts-1)*gfx.VERTEX_STRIDE),t,OFF_U2)
   }
   if pressure>0.0 { for side in [-1.0,1.0] { _jet(eye,side,t,pressure) } }
   gfx.draw_effect_vertices(ptr_add(_fx_mesh,first*gfx.VERTEX_STRIDE),_fx_verts-first)
   _fx_verts=first
}

fn draw(list eye) {
   def int now=ticks()
   def f64 dt=_fx_last_ns>0 ? low(0.05,high(0.0,float(now-_fx_last_ns)/1000000000.0)) : 0.0
   _fx_last_ns=now
   if _fx_live==0 && _fx_marked==0 && _fx_verts==0 { return }
   ;; Flash and tracer may already be queued. Holes go underneath by depth.
   if _fx_marked>0 { _marks_mesh(eye) }
   if _fx_live>0 { _particle_mesh(eye,false) }
   if _fx_verts>2 { gfx.draw_effect_vertices(_fx_mesh,_fx_verts-_fx_verts%3) }
   _fx_verts=0
   if dt>0.0 { advance(dt) }
}
