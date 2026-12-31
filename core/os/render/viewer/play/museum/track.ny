;; Keywords: rally track circuit loop jump ramp bank road kerb lap
;; The Lab's driving ground, north of the move course: a closed circuit with
;; banked corners, two loops, a big jump and an elevated run on pillars; a
;; row of ramps of 8 to 30 degrees with landings, a drift pad and a pit by
;; the spawn. Everything is made here at run time: one centre line is
;; sampled, a road is swept along it, and the same faces that are drawn are
;; the ones the wheels roll on, so there is no seam between the two.
;;
;; The line runs through corner points joined by arcs. A loop is a point
;; where the road leaves the ground, turns over with a radius that tightens
;; to the top, and comes down one lane to the side.
module core.os.render.viewer.play.museum.track(target,toward,lanes,lane_spot,sky_spot,BAYS,prepare,release,tree,draw,cast_track,guide,along,length,sample,regenerate,variant,altitude,restore_street,jumps,jump_z,button_near,SECTORS,SPAWN,PIT,in_pit,DRIFT,ROAD,props)
use core
use core.math (sin,cos,sqrt,abs,atan2)
use core.tbuf (f64buf_new)
use core.math.physics.bvh as tri
use core.math.physics.trace as cast
use core.math.physics.bvh (read_f,write_f,low,high)
use core.os.render as gfx
use core.os.render.viewer.graphics.geometry.matrix as matrix
use core.os.render.viewer.engine.world.exhibits.plan as plan
use core.os.render.viewer.base.shared (store_vertex64_typed)
use core.os.render.viewer.base.shared.utils as render_utils

;; Owner tag of the road's faces in the collision tree.
def int ROAD=71001
def int WALL=71002
def int SECTORS=12
def f64 TOP=0.05
def f64 HALF=5.0
def f64 PI2=6.283185307179586

fn SPAWN() list { "Where the car waits: x, z, yaw." return [-29.0,-50.0,0.0] }

fn PIT() list { "The pit's floor: x0, x1, z0, z1." return [-34.0,-24.0,-59.0,-45.0] }

fn BAYS() list {
   "Where each vehicle parks beside the pit road, nose to the road: x, z, half the bay's width, name."
   return [[-22.75,-64.0,2.1,"RALLY"],[-22.75,-68.3,2.1,"COUPE"],[-22.75,-81.5,2.1,"4X4"],[-22.75,-87.2,3.2,"ROCK"],[-22.75,-72.6,2.1,"SPORT"],[-22.75,-76.9,2.1,"HATCH"],
      [-22.75,-92.65,2.1,"SPRINT"],[-22.75,-96.95,2.1,"RAID"],[-22.75,-100.45,1.35,"MOTO"]]
}

fn DRIFT() list { "The drift pad: x, z, radius." return [18.0,-140.0,17.0] }

fn in_pit(f64 x,f64 z) bool { def p=PIT() x>float(p[0]) && x<float(p[1]) && z>float(p[2]) && z<float(p[3]) }

;; Per sample: position 3, forward 3, up 3, half width, distance along,
;; kind (0 road, 1 loop, 2 gap to jump), rails (1 left, 2 right), kerbs.
def int ROW=16
mut ptr _tk_line=0
mut int _tk_n=0
mut f64 _tk_len=0.0
mut f64 _tk_start= -1.0
mut int _layout=0
mut ptr _tk_tree=0
mut bool _tk_visible=false
mut ptr _tk_verts=0
mut int _tk_used=0
mut int _tk_cap=0
mut list _tk_chunks=[]
mut list _tk_box=[]
mut ptr _tk_slab=0
mut int _tk_near=0
def int ASPHALT=0

;; Paint waits here until the mesh under it is closed, then gets a mesh of
;; its own that is drawn a hair nearer the eye. Lifting it a centimetre or
;; two is not enough: a depth buffer cannot tell that apart from 170 m on.
mut list _tk_paint=[]
mut int _tk_flat=0
mut list _tk_ink=[]

fn _byte(f64 x) int { int(low(1.0,high(0.0,x))*255.0+0.5) }

fn _ink(f64 r,f64 g,f64 b) int { _byte(r)|(_byte(g)<<8)|(_byte(b)<<16)|(255<<24) }

fn ROADS() int { _ink(0.105,0.115,0.135) }

fn WORN() int { _ink(0.088,0.096,0.113) }

fn LINE() int { _ink(0.86,0.85,0.81) }

fn CORAL() int { _ink(0.78,0.16,0.09) }

fn TEAL() int { _ink(0.10,0.40,0.40) }

fn PALE() int { _ink(0.60,0.585,0.55) }

fn DARK() int { _ink(0.05,0.055,0.07) }

fn STEEL() int { _ink(0.46,0.49,0.52) }

fn AMBER() int { _ink(0.90,0.48,0.08) }

;; ---- Meshes -------------------------------------------------------------------------
fn _open_mesh() { _tk_paint=[] _tk_flat=0 _tk_used=0 _tk_box=[1e9,1e9,1e9,-1e9,-1e9,-1e9] }

fn _corner(list p,list n,int ink) {
   if !_tk_visible { return }
   if _tk_used>=_tk_cap {
      def int more=_tk_cap>0 ? _tk_cap*2 : 24576
      def ptr next=malloc(more*gfx.VERTEX_STRIDE)
      if _tk_verts { memcpy(next,_tk_verts,_tk_used*gfx.VERTEX_STRIDE) free(_tk_verts) }
      _tk_verts=next _tk_cap=more
   }
   store_vertex64_typed(_tk_verts,_tk_used,float(p[0]),float(p[1]),float(p[2]),0.0,0.0,ink,-1,float(n[0]),float(n[1]),float(n[2]))
   for k in range(3) { if float(p[k])<float(_tk_box[k]) { _tk_box[k]=float(p[k]) } if float(p[k])>float(_tk_box[3+k]) { _tk_box[3+k]=float(p[k]) } }
   _tk_used+=1
}

fn _close_mesh() {
   _seal(0.0)
   for layer in [1,2] {
      _tk_used=0 _tk_box=[1e9,1e9,1e9,-1e9,-1e9,-1e9]
      for q in _tk_paint { if int(q[7])==layer { _tiles(q[0],q[1],q[2],q[3],q[4],q[5],int(q[6]),bool(q[8])) } }
      _seal(layer==1 ? 0.0005 : 0.0011)
   }
   _tk_paint=[]
}

fn _seal(f64 near) {
   ;; Send what was collected to the GPU. `near` is the share of its distance
   ;; a chunk is drawn closer by.
   if _tk_used==0 { return }
   def ptr idx=malloc(4*_tk_used)
   for i in range(_tk_used) { store32(idx,i,4*i) }
   def mesh=gfx.mesh_create_indexed(_tk_verts,_tk_used,idx,_tk_used,{"storage":"static","index_type_u32":true,"vc_mode":1})
   free(idx)
   if !is_dict(mesh) { return }
   ;; One scratch buffer serves every chunk, so no mesh may free it.
   mesh["ptr"]=0 mesh["idx_ptr"]=0
   mesh["tex_id"]= -1 mesh["vc_mode"]=1 mesh["base_color_u32"]=0xffffffff mesh["material_u32"]=0x0000d000 mesh["material_slab"]=_tk_slab
   def b=_tk_box
   _tk_chunks=_tk_chunks.append([mesh,0.5*(float(b[0])+float(b[3])),0.5*(float(b[1])+float(b[4])),0.5*(float(b[2])+float(b[5])),
         0.5*(float(b[3])-float(b[0]))+0.1,0.5*(float(b[4])-float(b[1]))+0.1,0.5*(float(b[5])-float(b[2]))+0.1,near])
}

fn _sub(list a,list b) list { return [float(a[0])-float(b[0]),float(a[1])-float(b[1]),float(a[2])-float(b[2])] }

fn _dot(list a,list b) f64 { float(a[0])*float(b[0])+float(a[1])*float(b[1])+float(a[2])*float(b[2]) }

fn _cross(list a,list b) list { return [float(a[1])*float(b[2])-float(a[2])*float(b[1]),float(a[2])*float(b[0])-float(a[0])*float(b[2]),float(a[0])*float(b[1])-float(a[1])*float(b[0])] }

fn _unit(list a) list { def f64 l=1.0/sqrt(_dot(a,a)+1e-18) return [float(a[0])*l,float(a[1])*l,float(a[2])*l] }

fn _mad(list a,list b,f64 s) list { return [float(a[0])+float(b[0])*s,float(a[1])+float(b[1])*s,float(a[2])+float(b[2])*s] }

;; A quad a b c d seen from the side `out`; smooth normals n0 (a, b) and n1 (c, d) when given.
fn _tiles(list a,list b,list c,list d,list p,list q,int ink,bool turned) {
   if turned { _corner(a,p,ink) _corner(d,q,ink) _corner(c,q,ink) _corner(a,p,ink) _corner(c,q,ink) _corner(b,p,ink) }
   else { _corner(a,p,ink) _corner(b,p,ink) _corner(c,q,ink) _corner(a,p,ink) _corner(c,q,ink) _corner(d,q,ink) }
}

fn _quad(list a,list b,list c,list d,list out,int ink,int owner=0,bool seen=true,list n0=[],list n1=[]) {
   if !_tk_visible && owner==0 { return }
   mut list n=_cross(_sub(c,a),_sub(d,b))
   if _dot(n,n)<1e-14 { return }
   n=_unit(n)
   def bool turned=_dot(n,out)<0.0
   if turned { n=[-float(n[0]),-float(n[1]),-float(n[2])] }
   def p=n0.len==3 ? n0 : n,q=n1.len==3 ? n1 : n
   if seen && _tk_visible {
      if _tk_flat>0 { _tk_paint=_tk_paint.append([a,b,c,d,p,q,ink,_tk_flat,turned]) }
      else { _tiles(a,b,c,d,p,q,ink,turned) }
   }
   if owner!=0 {
      if turned { _face(a,d,c,owner) _face(a,c,b,owner) } else { _face(a,b,c,owner) _face(a,c,d,owner) }
   }
}

fn _face(list a,list b,list c,int owner) {
   def n=_cross(_sub(b,a),_sub(c,a))
   if _dot(n,n)<1e-12 { return }
   _=tri.add(_tk_tree,float(a[0]),float(a[1]),float(a[2]),float(b[0]),float(b[1]),float(b[2]),float(c[0]),float(c[1]),float(c[2]),owner)
}

;; A box from its centre, half extents and turn about y. What shows has a
;; small bevel on every edge to catch the light; wheels meet the plain box.
fn _block(f64 x,f64 y,f64 z,f64 hx,f64 hy,f64 hz,int ink,int owner=0,f64 turn=0.0) {
   def f64 c=cos(turn),s=sin(turn)
   mut list p=[]
   for k in range(8) {
      def f64 a=(k&1)==0 ? -hx : hx,b=(k&2)==0 ? -hy : hy,d=(k&4)==0 ? -hz : hz
      p=p.append([x+a*c+d*s,y+b,z-a*s+d*c])
   }
   for f in [[0,1,3,2,0],[4,5,7,6,0],[0,2,6,4,1],[1,3,7,5,1],[2,3,7,6,2],[0,1,5,4,2]] {
      def a=p[int(f[0])],b=p[int(f[1])],e=p[int(f[2])],d=p[int(f[3])]
      def mid=[0.25*(float(a[0])+float(b[0])+float(e[0])+float(d[0]))-x,0.25*(float(a[1])+float(b[1])+float(e[1])+float(d[1]))-y,0.25*(float(a[2])+float(b[2])+float(e[2])+float(d[2]))-z]
      if owner!=0 { _quad(a,b,e,d,mid,ink,owner,false) }
   }
   if _tk_visible { _bevel(x,y,z,hx,hy,hz,c,s,ink) }
}

fn _bevel(f64 x,f64 y,f64 z,f64 hx,f64 hy,f64 hz,f64 c,f64 s,int ink) {
   def f64 e=low(0.05,0.28*low(hx,low(hy,hz)))
   def h=[hx,hy,hz]
   ;; Every corner of the box as three points, one on each face it joins.
   mut list at=[]
   for k in range(8) {
      def q=[(k&1)==0 ? -1.0 : 1.0,(k&2)==0 ? -1.0 : 1.0,(k&4)==0 ? -1.0 : 1.0]
      for face in range(3) {
         mut list v=[]
         for m in range(3) { def f64 full=float(h[m]),in_=full-e v=v.append(float(q[m])*(m==face ? full : in_)) }
         at=at.append([x+float(v[0])*c+float(v[2])*s,y+float(v[1]),z-float(v[0])*s+float(v[2])*c])
      }
   }
   for face in range(3) {
      def int one=1<<((face+1)%3),two=1<<((face+2)%3)
      for side in range(2) {
         def int k=side<<face
         def f64 w=side==0 ? -1.0 : 1.0
         def out=[face==0 ? w*c : (face==2 ? w*s : 0.0),face==1 ? w : 0.0,face==0 ? -w*s : (face==2 ? w*c : 0.0)]
         _quad(at[3*k+face],at[3*(k+one)+face],at[3*(k+one+two)+face],at[3*(k+two)+face],out,ink)
      }
      ;; The four edges that run along this axis.
      def int fa=(face+1)%3,fb=(face+2)%3
      for k0 in [0,one,two,one+two] {
         def int k=int(k0),far=k+(1<<face)
         def a=at[3*k+fa],b=at[3*k+fb],d=at[3*far+fb],g=at[3*far+fa]
         def out=[0.25*(float(a[0])+float(b[0])+float(d[0])+float(g[0]))-x,0.25*(float(a[1])+float(b[1])+float(d[1])+float(g[1]))-y,0.25*(float(a[2])+float(b[2])+float(d[2])+float(g[2]))-z]
         _quad(a,b,d,g,out,ink)
      }
   }
   for k in range(8) {
      def a=at[3*k],b=at[3*k+1],d=at[3*k+2]
      mut list n=_unit(_cross(_sub(b,a),_sub(d,a)))
      def bool turned=_dot(n,[float(a[0])-x,float(a[1])-y,float(a[2])-z])<0.0
      if turned { n=[-float(n[0]),-float(n[1]),-float(n[2])] }
      _corner(a,n,ink) _corner(turned ? d : b,n,ink) _corner(turned ? b : d,n,ink)
   }
}

fn _column(f64 x,f64 z,f64 y0,f64 y1,f64 r,int ink,int owner=WALL,int sides=20,bool lid=false) {
   for i in range(sides) {
      def f64 a=PI2*float(i)/float(sides),b=PI2*float(i+1)/float(sides)
      def n0=[cos(a),0.0,sin(a)],n1=[cos(b),0.0,sin(b)]
      _quad([x+r*cos(a),y0,z+r*sin(a)],[x+r*cos(a),y1,z+r*sin(a)],[x+r*cos(b),y1,z+r*sin(b)],[x+r*cos(b),y0,z+r*sin(b)],[cos(a),0.0,sin(a)],ink,owner,true,n0,n1)
      if lid {
         def up=[0.0,1.0,0.0],m=[x,y1,z],p=[x+r*cos(a),y1,z+r*sin(a)],q=[x+r*cos(b),y1,z+r*sin(b)]
         _corner(m,up,ink) _corner(q,up,ink) _corner(p,up,ink)
         if owner!=0 { _face(m,q,p,owner) }
      }
   }
}

;; ---- The centre line -------------------------------------------------------------------
fn _emit(list p,list f,list u,f64 half,int kind,int rails,f64 kerb) {
   def int o=ROW*_tk_n
   for k in range(3) { write_f(_tk_line,o+k,float(p[k])) write_f(_tk_line,o+3+k,float(f[k])) write_f(_tk_line,o+6+k,float(u[k])) }
   write_f(_tk_line,o+9,half) write_f(_tk_line,o+11,float(kind)) write_f(_tk_line,o+12,float(rails)) write_f(_tk_line,o+13,kerb)
   _tk_n+=1
}

fn _ease(f64 x) f64 { def f64 t=low(1.0,high(0.0,x)) t*t*(3.0-2.0*t) }

;; Corners: x, z, radius, bank in radians, and what lies on the leg that
;; follows: "" or a loop [distance from the corner point, base radius, top radius].
fn _plan() list {
   def f64 east=float((_layout*19)%53),north=float((_layout*23)%49)
   def f64 turn=float((_layout*7)%12)
   return [
      [-62.0,-112.0,20.0,0.10,[]],
      [118.0+east,-112.0,26.0+turn,0.20,[52.0,11.0,6.0]],
      [109.6+east,-300.0-north,30.0+turn,0.24,[]],
      [-62.0,-300.0-north,26.0,0.20,[]],
      [-62.0,-236.0,22.0,0.12,[]],
      [62.0,-236.0,20.0,0.10,[]],
      [62.0,-176.0,20.0,0.10,[64.0,9.6,5.4]],
      [-62.0,-167.6,22.0,0.14,[]]]
}

def f64 SHIFT=8.4

;; Flat run of the line: x, z, forward x, forward z, bank, kind and loop angle, spaced by need.
fn _flat() list {
   def corners=_plan()
   def int n=corners.len
   mut list out=[]
   mut list entries=[]
   mut list exits=[]
   for i in range(n) {
      def a=corners[(i+n-1)%n],b=corners[i],c=corners[(i+1)%n]
      ;; A loop on the leg before moved the road to its far lane already.
      def before=_leg(a,b),after=_leg(b,c)
      def f64 dot=float(before[0])*float(after[0])+float(before[1])*float(after[1]),turn=float(before[0])*float(after[1])-float(before[1])*float(after[0])
      def f64 cut=float(b[2])*sqrt((1.0-dot)/(1.0+dot))
      entries=entries.append([before,cut,turn>0.0 ? 1.0 : -1.0])
   }
   for i in range(n) {
      def b=corners[i],c=corners[(i+1)%n],e=entries[i]
      def before=e[0],after=entries[(i+1)%n][0]
      def f64 r=float(b[2]),cut=float(e[1]),way=float(e[2]),bank=float(b[3])
      def f64 sx=float(b[0])-float(before[0])*cut,sz=float(b[1])-float(before[1])*cut
      ;; Centre of the arc: to the side the road turns to.
      def f64 rx= -float(before[1]),rz=float(before[0])
      def f64 ox=sx+rx*r*way,oz=sz+rz*r*way
      def f64 whole=2.0*_atan(cut/r)
      def int steps=int(r*whole/0.9)+1
      for k in range(steps) {
         def f64 t=float(k)/float(steps),a=whole*t*way
         def f64 fx=float(before[0])*cos(a)-float(before[1])*sin(a),fz=float(before[0])*sin(a)+float(before[1])*cos(a)
         ;; The bank comes in and out over the ends of the arc.
         def f64 lean=bank*way*_ease(low(t,1.0-t)*r*whole/11.0)
         out=out.append([ox+fz*r*way,oz-fx*r*way,fx,fz,lean,0,0.0])
      }
      ;; The straight to the next arc, with its loop.
      def f64 ex=float(b[0])+float(after[0])*cut,ez=float(b[1])+float(after[1])*cut
      def f64 next_cut=float(entries[(i+1)%n][1])
      def loop=b[4]
      mut f64 gx=float(c[0])-float(after[0])*next_cut,gz=float(c[1])-float(after[1])*next_cut
      if loop.len==3 {
         def f64 lx=float(b[0])+float(after[0])*float(loop[0]),lz=float(b[1])+float(after[1])*float(loop[0])
         out=_run(out,ex,ez,lx,lz,after)
         def int turns=150
         mut f64 u=0.0,up=0.0
         for k in range(turns) {
            def f64 a=PI2*float(k)/float(turns)
            out=out.append([lx+float(after[0])*u+float(after[1])*_side(a),lz+float(after[1])*u-float(after[0])*_side(a),float(after[0]),float(after[1]),0.0,1,a,up])
            for s in range(4) {
               def f64 m=a+PI2*(float(s)+0.5)/float(4*turns),rad=float(loop[1])+(float(loop[2])-float(loop[1]))*0.5*(1.0-cos(m))
               u+=rad*cos(m)*PI2/float(4*turns) up+=rad*sin(m)*PI2/float(4*turns)
            }
         }
         out=_run(out,lx+float(after[0])*u+float(after[1])*SHIFT,lz+float(after[1])*u-float(after[0])*SHIFT,gx,gz,after)
      } else { out=_run(out,ex,ez,gx,gz,after) }
   }
   out
}

;; Sideways drift through a loop: none at its feet, one lane to the left by the end.
fn _side(f64 a) f64 { SHIFT*(a-sin(a))/PI2 }

fn _atan(f64 x) f64 { atan2(x,1.0) }

fn _leg(list a,list b) list {
   ;; Direction from one corner to the next, along the lane it leaves on.
   def f64 dx=float(b[0])-float(a[0]),dz=float(b[1])-float(a[1])
   if abs(dx)>abs(dz) { return [dx>0.0 ? 1.0 : -1.0,0.0] }
   return [0.0,dz>0.0 ? 1.0 : -1.0]
}

fn _run(list out,f64 x0,f64 z0,f64 x1,f64 z1,list f) list {
   def f64 len=sqrt((x1-x0)*(x1-x0)+(z1-z0)*(z1-z0))
   def int steps=int(len/1.0)+1
   mut list all=out
   for k in range(steps) {
      def f64 t=float(k)/float(steps)
      all=all.append([x0+(x1-x0)*t,z0+(z1-z0)*t,float(f[0]),float(f[1]),0.0,0,0.0])
   }
   all
}

;; Height of the road over a ground place, and 1 where it is left out for a jump.
fn _climb(f64 x,f64 z,f64 fx,f64 fz) list {
   ;; The big jump on the north straight, driven west: a lip of 11 degrees,
   ;; sixteen metres of air, a landing that falls away and runs out.
   if fx< -0.9 && z< -290.0 {
      def f64 s=48.0-x
      if s>0.0 && s<=24.0 { return [2.3*(s/24.0)*(s/24.0)*(0.85+0.15*s/24.0),0] }
      if s>24.0 && s<40.0 { return [0.0,2] }
      if s>=40.0 && s<82.0 { def f64 t=(s-40.0)/42.0 return [2.05*(1.0-_ease(0.10+0.90*t))/(1.0-_ease(0.10)),0] }
      return [0.0,0]
   }
   ;; Up to the elevated run, along it, and down again.
   if z< -167.0 && z> -290.0 && x<80.0 {
      if fz>0.4 && x< -40.0 { return [7.0*_ease((z+288.0)/40.0),0] }
      if z< -225.0 { return [7.0-0.9*_ease((x-10.0)/30.0)*_ease((52.0-x)/12.0)*0.0+0.0,0] }
      if x>40.0 { return [7.0-3.2*_ease((z+226.0)/42.0),0] }
      ;; Three rollers on the way down to the second loop.
      def f64 t=(48.0-x)/40.0
      return [3.8*(1.0-_ease(t)),0]
   }
   return [0.0,0]
}

fn _build_line() {
   def flat=_flat()
   _tk_line=f64buf_new(ROW*(flat.len+4))
   _tk_n=0
   for i in range(flat.len) {
      def e=flat[i]
      def f64 x=float(e[0]),z=float(e[1]),fx=float(e[2]),fz=float(e[3])
      def f64 rx= -fz,rz=fx
      if int(e[5])==1 {
         def f64 a=float(e[6])
         ;; Forward and up turn together; the lane slides left as they do.
         def f64 slide=SHIFT*(1.0-cos(a))/PI2/9.0
         def f=_unit([fx*cos(a)-rx*slide,sin(a),fz*cos(a)-rz*slide]),r=[rx,0.0,rz]
         def u=_unit(_cross(r,f))
         _emit([x,TOP+float(e[7]),z],f,u,3.6,1,3,0.0)
         continue
      }
      def climb=_climb(x,z,fx,fz)
      def f64 y=float(climb[0])
      ;; Slope from the heights just before and after.
      def f64 y0=float(_climb(x-fx*0.5,z-fz*0.5,fx,fz)[0]),y1=float(_climb(x+fx*0.5,z+fz*0.5,fx,fz)[0])
      mut f64 slope=int(climb[1])==2 ? 0.0 : y1-y0
      if int(_climb(x+fx*0.5,z+fz*0.5,fx,fz)[1])==2 { slope=2.0*(y-y0) }
      if int(_climb(x-fx*0.5,z-fz*0.5,fx,fz)[1])==2 { slope=2.0*(y1-y) }
      def f64 lean=float(e[4])
      ;; The bank turns about the inner edge: positive leans right (the right side low).
      def f64 lift=HALF*abs(sin(lean))
      def f=_unit([fx,slope,fz])
      def r=_unit([rx*cos(lean),-sin(lean),rz*cos(lean)])
      def u=_unit(_cross(r,f))
      ;; Narrow toward a loop.
      mut f64 half=HALF
      for j in [18,12,6,0,-6,-12,-18] {
         def k=flat[(i+int(j)+flat.len)%flat.len]
         if int(k[5])==1 { half=3.6 }
      }
      if half==HALF {
         mut int away=99
         for j in range(-34,35) { if int(flat[(i+j+flat.len)%flat.len][5])==1 { def int d=j<0 ? -j : j if d<away { away=d } } }
         if away<34 { half=3.6+(HALF-3.6)*_ease(float(away-18)/16.0) }
      }
      ;; Rails where a fall or the outside of a corner asks for one.
      mut int rails=0
      if y>1.0 && z> -290.0 { rails=3 }
      if lean>0.03 { rails=rails|1 } elif lean< -0.03 { rails=rails|2 }
      _emit([x,TOP+y+lift,z],f,u,half,int(climb[1]),rails,abs(float(e[4]))>0.02 ? 1.0 : 0.0)
   }
   ;; Distance along.
   mut f64 s=0.0
   for i in range(_tk_n) {
      write_f(_tk_line,ROW*i+10,s)
      def int a=ROW*i,b=ROW*((i+1)%_tk_n)
      def f64 dx=read_f(_tk_line,b)-read_f(_tk_line,a),dy=read_f(_tk_line,b+1)-read_f(_tk_line,a+1),dz=read_f(_tk_line,b+2)-read_f(_tk_line,a+2)
      s+=sqrt(dx*dx+dy*dy+dz*dz)
   }
   _tk_len=s
}

fn _row(int i,int o) list { def int k=ROW*(i%_tk_n)+o return [read_f(_tk_line,k),read_f(_tk_line,k+1),read_f(_tk_line,k+2)] }

fn _num(int i,int o) f64 { read_f(_tk_line,ROW*(i%_tk_n)+o) }

;; ---- Sweeping the road -------------------------------------------------------------------
fn _sweep(int i) {
   def int j=(i+1)%_tk_n,kind=int(_num(i,11))
   if kind==2 || int(_num(j,11))==2 {
      ;; Close the end of the ramp and of the landing.
      if kind!=2 { _lip(i,1.0) }
      if kind==2 && int(_num(j,11))!=2 { _lip(j,-1.0) }
      return
   }
   def p=_row(i,0),q=_row(j,0),n0=_row(i,6),n1=_row(j,6)
   def r0=_cross(_row(i,3),n0),r1=_cross(_row(j,3),n1)
   def f64 w0=_num(i,9),w1=_num(j,9)
   def bool loop=kind==1
   def l0=_mad(p,r0,-w0),l1=_mad(q,r1,-w1),e0=_mad(p,r0,w0),e1=_mad(q,r1,w1)
   _quad(l0,e0,e1,l1,n0,ROADS(),ROAD,true,n0,n1)
   ;; Paint: edge lines, a broken middle line, chevrons of colour up a loop.
   _stripe(p,q,r0,r1,n0,n1,-w0+0.30,-w0+0.46,-w1+0.30,-w1+0.46,LINE())
   ;; The edge line opens where the pit road comes in.
   def bool mouth=!loop && abs(float(p[0])+29.0)<9.8 && abs(float(p[2])+112.0)<1.0
   if !mouth { _stripe(p,q,r0,r1,n0,n1,w0-0.46,w0-0.30,w1-0.46,w1-0.30,LINE()) }
   ;; Tyres have worn two darker bands into each lane.
   if !loop {
      for m in [-1.0,1.0] { for t in [0.30,0.68] {
            def f64 k=float(m)*float(t)
            _stripe(p,q,r0,r1,n0,n1,k*w0-0.26,k*w0+0.26,k*w1-0.26,k*w1+0.26,WORN())
         } }
   }
   def int beat=int(_num(i,10)/3.0)
   ;; A stud in each gap of the middle line.
   if !loop && beat%2==1 && int((_num(i,10)-1.5)/3.0)!=int((_num(i+_tk_n-1,10)-1.5)/3.0) && float(n0[1])>0.985 {
      def f=_row(i,3)
      _block(float(p[0]),float(p[1])+0.016,float(p[2]),0.055,0.016,0.045,AMBER(),0,atan2(float(f[0]),float(f[2])))
   }
   if !loop && beat%2==0 { _stripe(p,q,r0,r1,n0,n1,-0.07,0.07,-0.07,0.07,LINE()) }
   if loop && int(_num(i,10)/1.6)%2==0 { _stripe(p,q,r0,r1,n0,n1,-0.55,0.55,-0.55,0.55,int(_num(i,10)/1.6)%4==0 ? AMBER() : CORAL()) }
   ;; Both edges of a banked span must agree on whether it is a
   ;; bridge. Otherwise the low side can leave half the underside open.
   def bool pillar=_decked(i,j)
   def int rails=int(_num(i,12))
   for side in [-1.0,1.0] {
      def f64 sd=float(side)
      def bool kerb=_num(i,13)>0.0 && _num(j,13)>0.0
      def f64 k=kerb ? 0.75 : 0.0
      mut a0=_mad(p,r0,sd*w0),a1=_mad(q,r1,sd*w1)
      if kerb {
         def b0=_mad(_mad(p,r0,sd*(w0+k)),n0,0.015),b1=_mad(_mad(q,r1,sd*(w1+k)),n1,0.015)
         ;; Cast in blocks with a rounded back; the wheel feels a flat one.
         _quad(a0,b0,b1,a1,n0,0,ROAD,false)
         def int ink=int(_num(i,10)/1.35)%2==0 ? CORAL() : LINE()
         mut list u0=a0,u1=a1
         for e in [[0.14,0.034],[0.50,0.044],[0.92,0.034],[1.0,0.015]] {
            def f64 g=k*float(e[0]),up=float(e[1])
            def v0=_mad(_mad(p,r0,sd*(w0+g)),n0,up),v1=_mad(_mad(q,r1,sd*(w1+g)),n1,up)
            _quad(u0,v0,v1,u1,n0,ink)
            u0=v0 u1=v1
         }
         a0=b0 a1=b1
      }
      def f64 h0=float(a0[1]),h1=float(a1[1])
      def out=[float(r0[0])*sd,0.0,float(r0[2])*sd]
      if pillar {
         ;; A deck: its edge and underside.
         def f64 deep=loop ? 0.32 : 0.45
         def c0=_mad(a0,n0,-deep),c1=_mad(a1,n1,-deep)
         _quad(a0,c0,c1,a1,[float(r0[0])*sd,float(r0[1])*sd,float(r0[2])*sd],loop ? TEAL() : PALE(),WALL)
         if !loop {
            ;; A coping stone stands a little proud of the edge beam.
            def o0=[float(r0[0])*sd,float(r0[1])*sd,float(r0[2])*sd],o1=[float(r1[0])*sd,float(r1[1])*sd,float(r1[2])*sd]
            def t0=_mad(a0,o0,0.09),t1=_mad(a1,o1,0.09),k0=_mad(t0,n0,-0.13),k1=_mad(t1,n1,-0.13)
            _quad(a0,t0,t1,a1,n0,PALE()) _quad(t0,k0,k1,t1,o0,PALE())
            _quad(k0,_mad(a0,n0,-0.17),_mad(a1,n1,-0.17),k1,[-float(n0[0]),-float(n0[1]),-float(n0[2])],PALE())
         }
         if sd<0.0 {
            def m0=_mad(_mad(p,r0,w0+k),n0,(kerb ? 0.015 : 0.0)-deep),m1=_mad(_mad(q,r1,w1+k),n1,(kerb ? 0.015 : 0.0)-deep)
            _quad(c0,m0,m1,c1,[-float(n0[0]),-float(n0[1]),-float(n0[2])],loop ? TEAL() : PALE(),WALL)
         }
      } elif h0>0.16 || h1>0.16 {
         ;; A bank of earth down to the floor, steep but smooth to climb.
         def f64 f0=0.35+0.45*h0,f1=0.35+0.45*h1
         def b0=[float(a0[0])+float(out[0])*f0,0.0,float(a0[2])+float(out[2])*f0],b1=[float(a1[0])+float(out[0])*f1,0.0,float(a1[2])+float(out[2])*f1]
         _quad(a0,b0,b1,a1,[float(out[0]),0.6,float(out[2])],PALE(),ROAD)
      } else {
         def b0=[float(a0[0])+float(out[0])*0.55,0.0,float(a0[2])+float(out[2])*0.55],b1=[float(a1[0])+float(out[0])*0.55,0.0,float(a1[2])+float(out[2])*0.55]
         _quad(a0,b0,b1,a1,[0.0,1.0,0.0],kerb ? PALE() : ROADS(),ROAD)
      }
      if !pillar {
         def int prev=(i+_tk_n-1)%_tk_n,next=(j+1)%_tk_n
         if int(_num(prev,11))==2 || _decked(prev,i) { _bank_end(i,sd,k,-1.0,int(_num(prev,11))==2) }
         if int(_num(next,11))==2 || _decked(j,next) { _bank_end(j,sd,k,1.0,int(_num(next,11))==2) }
      }
      if (rails&(sd<0.0 ? 1 : 2))!=0 && (int(_num(j,12))&(sd<0.0 ? 1 : 2))!=0 { _rail(i,a0,a1,r0,r1,n0,n1,sd,loop) }
   }
}

fn _stripe(list p,list q,list r0,list r1,list n0,list n1,f64 a0,f64 b0,f64 a1,f64 b1,int ink) {
   def f64 up=0.016
   _tk_flat=2
   _quad(_mad(_mad(p,r0,a0),n0,up),_mad(_mad(p,r0,b0),n0,up),_mad(_mad(q,r1,b1),n1,up),_mad(_mad(q,r1,a1),n1,up),n0,ink,0,true,n0,n1)
   _tk_flat=0
}

fn _decked(int i,int j) bool {
   int(_num(i,11))==1 || (_num(i,1)>2.7 && _num(j,1)>2.7 && _num(i,2)> -290.0)
}

;; Close the shoulder at a jump and the whole bank at a bridge abutment.
fn _bank_end(int i,f64 side,f64 kerb,f64 way,bool lip) {
   def p=_row(i,0),f=_row(i,3),n=_row(i,6),r=_cross(f,n)
   def edge=_mad(p,r,side*_num(i,9)),a=lip ? edge : p
   def b=_mad(_mad(edge,r,side*kerb),n,kerb>0.0 ? 0.015 : 0.0)
   def f64 h=float(b[1])
   if h<0.10 { return }
   def f64 foot=side*(h>0.16 ? 0.35+0.45*h : 0.55)
   def c=[float(b[0])+float(r[0])*foot,0.0,float(b[2])+float(r[2])*foot]
   _quad(a,b,c,[float(a[0]),0.0,float(a[2])],[float(f[0])*way,0.0,float(f[2])*way],PALE(),WALL)
}

fn _lip(int i,f64 way) {
   def p=_row(i,0),f=_row(i,3),n=_row(i,6)
   def r=_cross(f,n)
   def f64 w=_num(i,9)
   def a=_mad(p,r,-w),b=_mad(p,r,w)
   _quad(a,b,[float(b[0]),0.0,float(b[2])],[float(a[0]),0.0,float(a[2])],[float(f[0])*way,0.0,float(f[2])*way],AMBER(),WALL)
}

fn _rail(int i,list a0,list a1,list r0,list r1,list n0,list n1,f64 sd,bool loop) {
   ;; A pressed steel beam on posts; the wall the car leans on is plain.
   def s0=[float(r0[0])*sd,float(r0[1])*sd,float(r0[2])*sd],s1=[float(r1[0])*sd,float(r1[1])*sd,float(r1[2])*sd]
   def in0=_mad(a0,s0,0.02),in1=_mad(a1,s1,0.02),inner=[-float(s0[0]),-float(s0[1]),-float(s0[2])]
   def f64 top=loop ? 0.55 : 0.86
   _quad(_mad(in0,n0,-0.02),_mad(in0,n0,top),_mad(in1,n1,top),_mad(in1,n1,-0.02),inner,STEEL(),WALL,false)
   def out0=_mad(in0,s0,0.14),out1=_mad(in1,s1,0.14)
   _quad(_mad(out0,n0,-0.02),_mad(out0,n0,top),_mad(out1,n1,top),_mad(out1,n1,-0.02),s0,STEEL(),WALL,false)
   _quad(_mad(in0,n0,top),_mad(out0,n0,top),_mad(out1,n1,top),_mad(in1,n1,top),n0,STEEL(),WALL,false)
   ;; The beam is rolled to a W: two soft ridges to the road, a valley between.
   def f64 low_=loop ? 0.22 : 0.46,tall=loop ? 0.32 : 0.38
   def int skin=loop ? LINE() : STEEL()
   mut list last0=[],last1=[]
   for e in range(9) {
      def f64 q=float(e)/8.0,deep=0.035+0.035*cos(PI2*2.0*q)
      def c0=_mad(_mad(in0,s0,deep),n0,low_+tall*q),c1=_mad(_mad(in1,s1,deep),n1,low_+tall*q)
      if e>0 { _quad(last0,c0,c1,last1,inner,skin) }
      last0=c0 last1=c1
   }
   ;; Its back, and the turned lips that give the plate some thickness.
   def b0=_mad(in0,s0,0.09),b1=_mad(in1,s1,0.09)
   _quad(_mad(b0,n0,low_),_mad(b0,n0,low_+tall),_mad(b1,n1,low_+tall),_mad(b1,n1,low_),s0,loop ? TEAL() : STEEL())
   _quad(last0,_mad(b0,n0,low_+tall),_mad(b1,n1,low_+tall),last1,n0,skin)
   _quad(_mad(_mad(in0,s0,0.07),n0,low_),_mad(b0,n0,low_),_mad(b1,n1,low_),_mad(_mad(in1,s1,0.07),n1,low_),[-float(n0[0]),-float(n0[1]),-float(n0[2])],skin)
   def int post=int(_num(i,10)/2.8)
   if post!=int(_num(i+_tk_n-1,10)/2.8) {
      def f=_row(i,3)
      def foot=_mad(in0,s0,0.12)
      for e in [[s0,0.03],[f,0.05],[[-float(f[0]),-float(f[1]),-float(f[2])],0.05],[inner,0.03]] {
         def d=e[0]
         def across=_unit(_cross(n0,d))
         def f64 wide=float(e[1])==0.03 ? 0.05 : 0.03
         def c=_mad(foot,d,float(e[1]))
         _quad(_mad(_mad(c,across,-wide),n0,-0.05),_mad(_mad(c,across,-wide),n0,top-0.04),_mad(_mad(c,across,wide),n0,top-0.04),_mad(_mad(c,across,wide),n0,-0.05),d,DARK())
      }
      ;; The post's head, and a reflector in the valley of the beam.
      def h=_mad(foot,n0,top-0.04)
      _quad(_mad(_mad(h,s0,-0.03),f,-0.05),_mad(_mad(h,s0,0.03),f,-0.05),_mad(_mad(h,s0,0.03),f,0.05),_mad(_mad(h,s0,-0.03),f,0.05),n0,DARK())
      if !loop {
         def m=_mad(_mad(in0,s0,0.030),n0,low_+tall*0.5)
         _quad(_mad(_mad(m,f,-0.06),n0,-0.035),_mad(_mad(m,f,-0.06),n0,0.035),_mad(_mad(m,f,0.06),n0,0.035),_mad(_mad(m,f,0.06),n0,-0.035),inner,sd<0.0 ? LINE() : AMBER())
      }
   }
}

fn _pillars() {
   mut f64 last= -100.0
   for i in range(_tk_n) {
      def f64 y=_num(i,1),s=_num(i,10)
      if int(_num(i,11))!=0 || y<3.2 || _num(i,2)< -290.0 || s-last<15.0 { continue }
      last=s
      def f64 x=_num(i,0),z=_num(i,2)
      def f=_row(i,3)
      def f64 turn=atan2(float(f[0]),float(f[2]))
      _block(x,y-0.75,z,4.4,0.30,0.55,PALE(),WALL,turn)
      for side in [-1.0,1.0] {
         def f64 sx=x+cos(turn)*3.1*float(side),sz=z-sin(turn)*3.1*float(side)
         _column(sx,sz,0.0,y-1.05,0.42,PALE())
         _block(sx,0.12,sz,0.72,0.12,0.72,DARK(),WALL,turn)
      }
   }
   ;; Towers that carry the loops: a pair of legs outside each, tied at the top.
   for i in range(_tk_n) {
      if int(_num(i,11))!=1 || (i>0 && int(_num(i-1,11))==1) { continue }
      mut int top=i
      mut int k=i
      while int(_num(k,11))==1 { if _num(k,1)>_num(top,1) { top=k } k+=1 }
      def p=_row(top,0),f=_row(i,3)
      def f64 h=float(p[1])+0.9
      def f64 rx= -float(f[2]),rz=float(f[0])
      for side in [-1.0,1.0] {
         def f64 sx=float(p[0])+rx*float(side)*9.4,sz=float(p[2])+rz*float(side)*9.4
         _block(sx,h*0.5,sz,0.34,h*0.5,0.34,TEAL(),WALL)
         _block(sx,0.15,sz,1.0,0.15,1.0,PALE(),WALL)
      }
      _block(float(p[0]),h+0.2,float(p[2]),abs(rx)*9.75+0.34,0.30,abs(rz)*9.75+0.34,TEAL(),WALL)
   }
}

;; ---- Ground works --------------------------------------------------------------------------
fn _plate(f64 x0,f64 x1,f64 z0,f64 z1,f64 y,int ink,bool edge=true) {
   ;; A thin slab on the floor with edges a wheel does not feel.
   _tk_flat=1
   _quad([x0,y,z0],[x1,y,z0],[x1,y,z1],[x0,y,z1],[0.0,1.0,0.0],ink,ROAD)
   _tk_flat=0
   if !edge { return }
   def f64 e=0.4
   _quad([x0,y,z0],[x0,y,z1],[x0-e,0.0,z1+e],[x0-e,0.0,z0-e],[0.0,1.0,0.0],ink,ROAD)
   _quad([x1,y,z0],[x1,y,z1],[x1+e,0.0,z1+e],[x1+e,0.0,z0-e],[0.0,1.0,0.0],ink,ROAD)
   _quad([x0,y,z0],[x1,y,z0],[x1+e,0.0,z0-e],[x0-e,0.0,z0-e],[0.0,1.0,0.0],ink,ROAD)
   _quad([x0,y,z1],[x1,y,z1],[x1+e,0.0,z1+e],[x0-e,0.0,z1+e],[0.0,1.0,0.0],ink,ROAD)
}

fn _paint(f64 x0,f64 x1,f64 z0,f64 z1,f64 y,int ink) {
   _tk_flat=2
   _quad([x0,y,z0],[x1,y,z0],[x1,y,z1],[x0,y,z1],[0.0,1.0,0.0],ink)
   _tk_flat=0
}

fn _glyph(str c) str {
   if c=="0" { return "111101101101111" } if c=="1" { return "010110010010111" }
   if c=="2" { return "111001111100111" } if c=="3" { return "111001111001111" }
   if c=="5" { return "111100111001111" } if c=="8" { return "111101111101111" }
   if c=="P" { return "111101111100100" } if c=="I" { return "111010010010111" }
   if c=="T" { return "111010010010010" } if c=="S" { return "111100111001111" }
   if c=="A" { return "111101111101101" } if c=="R" { return "111101110101101" }
   if c=="4" { return "101101111001001" } if c=="6" { return "111100111101111" }
   if c=="7" { return "111001010010010" } if c=="K" { return "101101110101101" }
   if c=="Y" { return "101101010010010" } if c=="N" { return "101111111111101" }
   if c=="E" { return "111100110100111" } if c=="W" { return "101101101111101" }
   if c=="L" { return "100100100100111" } if c=="C" { return "111100100100111" }
   if c=="O" { return "111101101101111" } if c=="U" { return "101101101101111" }
   if c=="H" { return "101101111101101" } if c=="X" { return "101101010101101" }
   if c=="B" { return "110101110101110" } if c=="G" { return "111100101101111" }
   if c=="D" { return "110101101101110" } if c=="M" { return "101111111101101" }
   if c=="V" { return "101101101101010" }
   if c=="o" { return "111101111000000" }
   "000000000000000"
}

;; Letters painted on the floor, read by a driver heading along (fx,fz).
fn _word(str text,f64 x,f64 z,f64 fx,f64 fz,f64 size,f64 y,int ink) {
   def f64 rx= -fz,rz=fx
   def int n=text.len
   _tk_flat=2
   for i in range(n) {
      def g=_glyph(text[i:i+1])
      for k in range(15) {
         if g[k:k+1]!="1" { continue }
         def f64 a=(float(i)*4.0+float(k%3)-0.5*float(n*4-1))*size,b=(4.0-float(int(k/3))-2.5)*size*1.5
         def f64 px=x+rx*a+fx*b,pz=z+rz*a+fz*b,h=size*1.5
         _quad([px,y,pz],[px+rx*size,y,pz+rz*size],[px+rx*size+fx*h,y,pz+rz*size+fz*h],[px+fx*h,y,pz+fz*h],[0.0,1.0,0.0],ink)
      }
   }
   _tk_flat=0
}

def f64 APRON=0.008
def f64 SLALOM=0.024
def f64 PROVING_TOP=0.022

;; One ramp driven along (fx,fz) from its foot, and the landing it aims at.
fn _ramp(f64 x,f64 z,f64 fx,f64 fz,f64 half,f64 angle,f64 rise,f64 radius,f64 throw_,f64 down,f64 base=0.0) {
   def f64 rx= -fz,rz=fx
   ;; Profile: an arc from flat to the angle, then straight to the lip.
   def f64 arc=radius*sin(angle),arc_y=radius*(1.0-cos(angle))
   def f64 rest=(rise-arc_y)/(sin(angle)/cos(angle)),total=arc+rest
   mut f64 u0=0.0,y0=0.0
   mut list m0=[0.0,1.0,0.0]
   ;; Even angle steps keep the change in pitch small at a steep lip.
   ;; The tangent section and end wall share the last pair of vertices.
   def int steps=1+int(angle*24.0)
   for i in range(1,steps+2) {
      def bool straight=i>steps
      def f64 lean=straight ? angle : angle*float(i)/float(steps)
      def f64 u=straight ? total : radius*sin(lean),y=straight ? rise : radius*(1.0-cos(lean))
      def n=[-fx*sin(lean),cos(lean),-fz*sin(lean)]
      _slope(x,z,fx,fz,rx,rz,half,u0,y0+base,u,y+base,m0,n,ROADS())
      if straight {
         def f64 bar=low(1.0,1.6*cos(angle)/rest)
         _stripe2(x,z,fx,fz,rx,rz,half,u-bar*rest,y+base-bar*(rise-arc_y),u,y+base,n)
      }
      u0=u y0=y m0=n
   }
   def a=[x+fx*total-rx*half,rise+base,z+fz*total-rz*half],b=[x+fx*total+rx*half,rise+base,z+fz*total+rz*half]
   _quad(a,b,[float(b[0]),0.0,float(b[2])],[float(a[0]),0.0,float(a[2])],[fx,0.0,fz],AMBER(),WALL)
   if throw_<=0.0 { return }
   ;; The landing: a back wall, a crest and a long slope that flattens out.
   def f64 far=total+throw_,tall=rise*0.80,long=tall*tan_(down)*2.4
   def f64 lead=tall*1.2
   u0=far-lead y0=0.0 m0=[-fx*0.6,0.8,-fz*0.6]
   for i in range(1,17) {
      def f64 u=i<=3 ? far-lead+lead*float(i)/3.0 : far+long*float(i-3)/13.0
      def f64 y=i<=3 ? tall*_ease(float(i)/3.0) : tall*(1.0-_ease(0.12+0.88*float(i-3)/13.0))/(1.0-_ease(0.12))
      def n=_unit([-fx*(y-y0),u-u0,-fz*(y-y0)])
      _slope(x,z,fx,fz,rx,rz,half+0.8,u0,y0+base,u,y+base,m0,n,i<=3 ? PALE() : ROADS())
      u0=u y0=y m0=n
   }
}

fn asin_(f64 s) f64 { atan2(s,sqrt(high(0.0,1.0-s*s))) }

fn tan_(f64 a) f64 { cos(a)/sin(a) }

fn _slope(f64 x,f64 z,f64 fx,f64 fz,f64 rx,f64 rz,f64 half,f64 u0,f64 y0,f64 u1,f64 y1,list n0,list n1,int ink) {
   def a=[x+fx*u0-rx*half,y0,z+fz*u0-rz*half],c=[x+fx*u0+rx*half,y0,z+fz*u0+rz*half]
   def d=[x+fx*u1+rx*half,y1,z+fz*u1+rz*half],e=[x+fx*u1-rx*half,y1,z+fz*u1-rz*half]
   _quad(a,c,d,e,n1,ink,ROAD,true,n0,n1)
   _quad(a,e,[float(e[0]),0.0,float(e[2])],[float(a[0]),0.0,float(a[2])],[-rx,0.0,-rz],PALE(),WALL)
   _quad(c,d,[float(d[0]),0.0,float(d[2])],[float(c[0]),0.0,float(c[2])],[rx,0.0,rz],PALE(),WALL)
   _tk_flat=2
   for s in [-1.0,1.0] {
      def f64 i=float(s)*(half-0.18),o=float(s)*(half-0.02)
      _quad([x+fx*u0+rx*i,y0+0.016,z+fz*u0+rz*i],[x+fx*u0+rx*o,y0+0.016,z+fz*u0+rz*o],[x+fx*u1+rx*o,y1+0.016,z+fz*u1+rz*o],[x+fx*u1+rx*i,y1+0.016,z+fz*u1+rz*i],n1,LINE(),0,true,n0,n1)
   }
   _tk_flat=0
}

fn _stripe2(f64 x,f64 z,f64 fx,f64 fz,f64 rx,f64 rz,f64 half,f64 u0,f64 y0,f64 u1,f64 y1,list n) {
   ;; Warning bars at the lip.
   _tk_flat=2
   for k in range(6) {
      def f64 a=(float(k)/6.0-0.5)*2.0*(half-0.3),b=a+(half-0.3)/6.0
      _quad([x+fx*u0+rx*a,y0+0.02,z+fz*u0+rz*a],[x+fx*u0+rx*b,y0+0.02,z+fz*u0+rz*b],[x+fx*u1+rx*b,y1+0.02,z+fz*u1+rz*b],[x+fx*u1+rx*a,y1+0.02,z+fz*u1+rz*a],n,CORAL(),0,true,n,n)
   }
   _tk_flat=0
}

fn _grounds() {
   ;; The pit by the spawn and the road that leads out to the circuit.
   def p=PIT()
   def f64 x0=float(p[0]),x1=float(p[1]),z0=float(p[2]),z1=float(p[3]),mid=0.5*(x0+x1)
   _plate(x0,x1,z0,z1,0.04,ROADS())
   _paint(x0+0.3,x0+0.45,z0+0.3,z1-0.3,0.056,LINE()) _paint(x1-0.45,x1-0.3,z0+0.3,z1-0.3,0.056,LINE())
   _paint(x0+0.3,x1-0.3,z1-0.45,z1-0.3,0.056,LINE())
   ;; The bay the car stands in, and its name.
   for s in [-1.0,1.0] { _paint(mid+float(s)*1.75-0.06,mid+float(s)*1.75+0.06,-53.2,-46.6,0.056,AMBER()) }
   _paint(mid-1.75,mid+1.75,-46.72,-46.6,0.056,AMBER())
   _word("PIT",mid,-56.6,0.0,-1.0,0.32,0.056,LINE())
   _open_road(mid,z0-0.4,-106.4,3.4)
   ;; One marked bay for every vehicle, along the east side of the road.
   _plate(-25.6,-20.15,-102.18,-61.2,0.036,ROADS(),false)
   for b in BAYS() {
      def f64 x=float(b[0]),z=float(b[1]),h=float(b[2])
      for s in [-1.0,1.0] { _paint(x-2.6,x+2.5,z+h*float(s)-0.05,z+h*float(s)+0.05,0.052,LINE()) }
      _paint(x+2.4,x+2.5,z-h,z+h,0.052,AMBER())
      _word(to_str(b[3]),x-3.75,z,1.0,0.0,0.13,0.052,LINE())
   }
}

fn _open_road(f64 x,f64 z0,f64 z1,f64 half) {
   ;; A plain two-lane link along z with sloped edges.
   def f64 e=0.4
   mut f64 z=z0
   while z>z1+0.01 {
      def f64 n=high(z1,z-8.0)
      _quad([x-half,0.04,z],[x+half,0.04,z],[x+half,0.04,n],[x-half,0.04,n],[0.0,1.0,0.0],ROADS(),ROAD)
      for s in [-1.0,1.0] {
         def f64 k=float(s)
         _quad([x+k*half,0.04,z],[x+k*(half+e),0.0,z],[x+k*(half+e),0.0,n],[x+k*half,0.04,n],[0.0,1.0,0.0],ROADS(),ROAD)
         def f64 stop=high(n,z1+6.0)
         if stop<z { _paint(low(x+k*(half-0.30),x+k*(half-0.16)),high(x+k*(half-0.30),x+k*(half-0.16)),stop,z,0.056,LINE()) }
      }
      if n>z1+5.0 { _paint(x-0.07,x+0.07,high(n,z-3.5),z-0.5,0.056,LINE()) }
      z=n
   }
   ;; Rounded mouth where it meets the circuit.
   for s in [-1.0,1.0] {
      mut f64 lx=x+float(s)*half,lz=z1+6.0
      for i in range(1,17) {
         def f64 a=1.5707963*float(i)/16.0,o=1.5707963*float(i-1)/16.0,ox=x+float(s)*(half+6.0),oz=z1+6.0
         ;; The edge line follows the curve out to the circuit's own.
         _tk_flat=2
         _quad([ox-float(s)*6.16*cos(o),0.056,oz-6.16*sin(o)],[ox-float(s)*6.30*cos(o),0.056,oz-6.30*sin(o)],[ox-float(s)*6.30*cos(a),0.056,oz-6.30*sin(a)],[ox-float(s)*6.16*cos(a),0.056,oz-6.16*sin(a)],[0.0,1.0,0.0],LINE())
         _tk_flat=0
         def f64 nx=x+float(s)*(half+6.0*(1.0-cos(a))),nz=z1+6.0-6.0*sin(a)
         _quad([x+float(s)*half,0.04,z1],[x+float(s)*half,0.04,z1+0.01],[nx,0.04,nz],[lx,0.04,lz],[0.0,1.0,0.0],ROADS(),ROAD)
         _face([x+float(s)*half,0.04,z1],[lx,0.04,lz],[nx,0.04,nz],ROAD)
         _corner3([x+float(s)*half,0.04,z1],[lx,0.04,lz],[nx,0.04,nz],ROADS())
         lx=nx lz=nz
      }
   }
}

fn _corner3(list a,list b,list c,int ink) {
   def n=[0.0,1.0,0.0]
   def bool turned=float(_cross(_sub(b,a),_sub(c,a))[1])<0.0
   _corner(a,n,ink) _corner(turned ? c : b,n,ink) _corner(turned ? b : c,n,ink)
}

fn _drift_pad() {
   def d=DRIFT()
   def f64 x=float(d[0]),z=float(d[1]),r=float(d[2])
   mut list ring0=[],ring1=[]
   for i in range(145) {
      def f64 a=PI2*float(i)/144.0
      def e0=[x+r*cos(a),0.04,z+r*sin(a)],e1=[x+(r+0.5)*cos(a),0.0,z+(r+0.5)*sin(a)]
      if i>0 {
         _corner3([x,0.04,z],ring0,e0,ROADS()) _face([x,0.04,z],ring0,e0,ROAD)
         _quad(ring0,ring1,e1,e0,[0.0,1.0,0.0],ROADS(),ROAD)
         ;; Rings to slide round, dashed and in colour.
         _tk_flat=2
         for c in [[6.0,CORAL()],[11.0,LINE()],[15.8,AMBER()]] {
            if i%8<2 && float(c[0])!=15.8 { continue }
            def f64 q=float(c[0]),b=PI2*float(i-1)/144.0
            _quad([x+(q-0.10)*cos(b),0.046,z+(q-0.10)*sin(b)],[x+(q+0.10)*cos(b),0.046,z+(q+0.10)*sin(b)],[x+(q+0.10)*cos(a),0.046,z+(q+0.10)*sin(a)],[x+(q-0.10)*cos(a),0.046,z+(q-0.10)*sin(a)],[0.0,1.0,0.0],int(c[1]))
         }
         _tk_flat=0
      }
      ring0=e0 ring1=e1
   }
}

fn _gate() {
   ;; Start and finish across the south straight at x 0.
   for side in [-1.0,1.0] {
      def f64 z= -112.0+float(side)*6.3
      _block(0.0,2.6,z,0.28,2.6,0.28,CORAL(),WALL)
      _block(0.0,0.14,z,0.65,0.14,0.65,PALE(),WALL)
      _block(0.0,0.33,z,0.40,0.05,0.40,DARK())
      _block(0.0,4.84,z,0.36,0.06,0.36,DARK())
   }
   ;; Lamps under the beam, a pale rail along its top.
   for i in range(7) { _block(0.0,4.86,-112.0+1.7*(float(i)-3.0),0.13,0.05,0.34,LINE()) }
   _block(0.0,5.84,-112.0,0.36,0.045,6.95,CORAL())
   _block(0.0,5.35,-112.0,0.32,0.45,6.9,DARK(),WALL)
   for i in range(26) { for k in range(2) {
         if (i+k)%2==0 { continue }
         def f64 z= -118.24+0.48*float(i)
         for s in [-1.0,1.0] {
            def f64 x=float(s)*0.33,y=5.35-0.36+0.36*float(k)
            _tk_flat=2
            _quad([x,y,z],[x,y+0.36,z],[x,y+0.36,z+0.48],[x,y,z+0.48],[float(s),0.0,0.0],LINE())
            _tk_flat=0
         }
      } }
   for i in range(20) { for k in range(4) {
         if (i+k)%2==0 { continue }
         _paint(-1.0+0.5*float(k),-0.5+0.5*float(k),-117.0+0.5*float(i),-116.5+0.5*float(i),0.071,LINE())
      } }
   _word("START",-9.0,-112.0,1.0,0.0,0.42,0.071,LINE())
}

fn _ramps() {
   ;; Four lanes driven west, north of the elevated run.
   def f64 k=0.0174532925
   for e in [[8.0,1.15,26.0,13.0,-256.0,"8o"],[15.0,2.0,24.0,24.0,-265.0,"15o"],[22.0,2.7,20.0,32.0,-274.0,"22o"],[30.0,3.4,17.0,37.0,-283.0,"30o"]] {
      def f64 a=float(e[0])*k,z=float(e[4])
      _ramp(52.0,z,-1.0,0.0,2.6,a,float(e[1]),float(e[2]),float(e[3]),low(a*0.8,0.30))
      _word(to_str(e[5]),60.0,z,-1.0,0.0,0.34,0.018,DARK())
      for i in range(6) { _paint(66.0+4.0*float(i),68.0+4.0*float(i),z-0.09,z+0.09,0.018,CORAL()) }
   }
}

fn props() list {
   "Loose things to drive through: [kind, x, y, z] of cones and foam blocks."
   mut list out=[]
   def d=DRIFT()
   for i in range(8) { def f64 a=PI2*(float(i)+0.5)/8.0 out=out.append(["cone",float(d[0])+2.4*cos(a),0.31,float(d[1])+2.4*sin(a)]) }
   ;; A wall of light blocks on the open floor west of the pad.
   for row in range(3) { for i in range(5-row) {
         out=out.append(["block",-30.0,0.36+0.71*float(row),-146.0+1.42*float(i)+0.71*float(row)])
      } }
   ;; The north street of the city is a smash alley: four walls with gaps to
   ;; dodge through, and barrels down the south one.
   for n in range(4) {
      def f64 x=137.0+36.0*float(n),side=n%2==0 ? -1.4 : 1.4
      for row in range(4) { for i in range(4) { out=out.append(["block",x,0.36+0.71*float(row),38.0+side+1.42*(float(i)-1.5)+(row%2==0 ? 0.0 : 0.71)]) } }
   }
   for i in range(12) { out=out.append(["barrel",126.0+14.0*float(i),0.45,-34.0+(i%2==0 ? 2.1 : -2.1)]) }
   ;; Two stacks by the way into the city.
   for z in [-1.6,5.6] { for row in range(3) { for i in range(3-row) { out=out.append(["barrel",100.0+0.63*(float(i)-0.5*float(2-row)),0.47+0.89*float(row),z]) } } }
   out
}

;; The west apron has a long unobstructed run-out. The higher takeoffs
;; have larger transition arcs so the change in pitch starts gradually.
fn jumps() list { return [[25,6.0,41.0],[35,10.0,39.0],[45,15.0,37.0],[55,21.0,36.0],[68,28.0,35.0],[78,36.0,34.0]] }

fn jump_z(int lane) f64 { lane==6 ? -115.2 : -46.0-11.5*float(lane) }

fn buttons() list { return [[-32.5,-54.0],[0.0,-105.0],[-101.5,-137.0]] }

fn button_near(f64 x,f64 y,f64 z) bool {
   if y>2.5 { return false }
   for at in buttons() {
      def f64 dx=x-float(at[0]),dz=z-float(at[1])
      if dx*dx+dz*dz<5.29 { return true }
   }
   false
}

fn _yard() {
   def pads=plan.driving_pads(),apron=pads[0],slalom=pads[1]
   _plate(float(apron[0]),float(apron[1]),float(apron[2]),float(apron[3]),APRON,ROADS(),false)
   for i in range(6) {
      def e=jumps()[i]
      def f64 z=jump_z(i)
      _ramp(-112.0,z,-1.0,0.0,4.55,float(e[0])*PI2/360.0,float(e[1]),float(e[2]),0.0,0.0,APRON)
      for x in [-50.0,-90.0] { _word(to_str(e[0])+"o",float(x),z,-1.0,0.0,0.54,0.026,LINE()) }
      for k in range(13) {
         def f64 x= -40.0-5.5*float(k)
         _paint(x-3.5,x,z+5.25,z+5.49,0.025,i<3 ? TEAL() : AMBER())
      }
      for k in range(6) {
         def f64 x= -177.0-50.0*float(k)
         _paint(x-0.42,x,z-4.9,z+4.9,0.03,k%2==0 ? CORAL() : LINE())
         _word(to_str(50*(k+1)),x-5.0,z,-1.0,0.0,0.37,0.034,LINE())
      }
   }
   ;; Slalom gates, washboard, alternating axle articulation and a row of
   ;; progressively taller tabletops. Leave a return lane between stations.
   _plate(float(slalom[0]),float(slalom[1]),float(slalom[2]),float(slalom[3]),SLALOM,ROADS(),false)
   for i in range(9) {
      def f64 x= -118.0-float(i)*11.8,z= -138.0+(i%2==0 ? 3.2 : -3.2)
      for side in [-1.0,1.0] {
         _column(x,z+3.45*float(side),0.0,1.45,0.28,i%2==0 ? TEAL() : CORAL())
         _block(x,1.2,z+3.45*float(side),0.29,0.083,0.29,LINE())
      }
      _paint(x-0.18,x+0.18,z-3.4,z+3.4,0.04,LINE())
   }
   for i in range(19) {
      def f64 x= -117.0-float(i)*5.5
      _block(x,0.064,-156.0,0.28,0.064,3.8,i%2==0 ? PALE() : AMBER(),ROAD)
      _block(x,0.09,-171.0+(i%2==0 ? 1.1 : -1.1),1.3,0.09,1.05,TEAL(),ROAD)
   }
   for i in range(4) {
      _ramp(-116.0-26.0*float(i),-188.0,-1.0,0.0,3.8,0.15+0.045*float(i),0.50+0.12*float(i),12.0,5.0,0.21,SLALOM)
   }
   ;; Skidpad with a concentric pair of rings and a marked figure eight.
   _tk_flat=2
   for cx in [-145.0,-184.0] {
      for k in range(72) {
         def f64 a=PI2*float(k)/72.0,b=PI2*float(k+1)/72.0
         for rad in [13.0,20.0] {
            def f64 x=float(cx),z= -211.0,r=float(rad)
            _quad([x+r*cos(a),0.042,z+r*sin(a)],[x+r*cos(b),0.042,z+r*sin(b)],[x+(r+0.24)*cos(b),0.042,z+(r+0.24)*sin(b)],[x+(r+0.24)*cos(a),0.042,z+(r+0.24)*sin(a)],[0.0,1.0,0.0],k%2==0 ? LINE() : TEAL())
         }
      }
   }
   _tk_flat=0
   for at in buttons() {
      def f64 x=float(at[0]),z=float(at[1])
      _call(x,z)
      _word("NEW",x,z+1.06,0.0,-1.0,0.13,0.072,TEAL())
   }
}

;; ---- The vertical wall ----------------------------------------------------------------
;; A long run-up, a wide curve and then straight up: how high a car gets is
;; its speed at the foot. Marked every five metres.
def f64 WALL_X= -345.0
def f64 WALL_R=40.0
def f64 WALL_TOP=190.0
def f64 WALL_HALF=5.0

fn wall() list { "The vertical wall: foot x, lane z, curve radius, top, half width." return [WALL_X,jump_z(6),WALL_R,WALL_TOP,WALL_HALF] }

fn _figure(str text,f64 x,f64 y,f64 z,f64 size,int ink) {
   ;; Letters standing on the wall, read by a driver coming from the east.
   def int n=text.len
   _tk_flat=2
   for i in range(n) {
      def g=_glyph(text[i:i+1])
      for k in range(15) {
         if g[k:k+1]!="1" { continue }
         def f64 a=z-(float(i)*4.0+float(k%3)-0.5*float(n*4-1))*size,b=y+(1.5-float(int(k/3)))*size*1.5
         _quad([x,b,a],[x,b,a-size],[x,b+size*1.5,a-size],[x,b+size*1.5,a],[1.0,0.0,0.0],ink)
      }
   }
   _tk_flat=0
}

fn _upright() {
   def f64 z=jump_z(6),h=WALL_HALF,face=WALL_X-WALL_R,b=APRON
   def int steps=40
   mut list p=[WALL_X,b,1.0]
   mut f64 last=0.0
   for i in range(1,steps+1) {
      def f64 a=0.25*PI2*float(i)/float(steps)
      def list q=[WALL_X-WALL_R*sin(a),b+WALL_R*(1.0-cos(a)),1.0]
      def f64 px=float(p[0]),py=float(p[1]),qx=float(q[0]),qy=float(q[1])
      def n0=[sin(last),cos(last),0.0],n1=[sin(a),cos(a),0.0]
      _quad([px,py,z-h],[px,py,z+h],[qx,qy,z+h],[qx,qy,z-h],n1,ROADS(),ROAD,true,n0,n1)
      ;; Its flanks, closed down to the floor.
      for s in [-1.0,1.0] {
         def f64 e=z+h*float(s)
         _quad([px,py,e],[qx,qy,e],[qx,0.0,e],[px,0.0,e],[0.0,0.0,float(s)],PALE(),WALL)
         _tk_flat=2
         def f64 i0=z+(h-0.20)*float(s),i1=z+(h-0.04)*float(s)
         _quad([px+0.016*sin(last),py+0.016,i0],[px+0.016*sin(last),py+0.016,i1],[qx+0.016*sin(a),qy+0.016,i1],[qx+0.016*sin(a),qy+0.016,i0],n1,LINE(),0,true,n0,n1)
         if i%4==2 { _quad([px+0.016*sin(last),py+0.016,z-0.35],[px+0.016*sin(last),py+0.016,z+0.35],[qx+0.016*sin(a),qy+0.016,z+0.35],[qx+0.016*sin(a),qy+0.016,z-0.35],n1,i%8==2 ? AMBER() : CORAL(),0,true,n0,n1) }
         _tk_flat=0
      }
      p=q last=a
   }
   def f64 y0=WALL_R+b
   mut f64 y=y0
   while y<WALL_TOP-0.01 {
      def f64 t=low(WALL_TOP,y+7.5)
      _quad([face,y,z-h],[face,y,z+h],[face,t,z+h],[face,t,z-h],[1.0,0.0,0.0],ROADS(),ROAD)
      y=t
   }
   ;; Every five metres a line, every ten its height.
   for k in range(int((WALL_TOP-y0)/5.0)) {
      def f64 at=WALL_R+5.0*float(k+1)
      def bool ten=(k+1)%2==0
      _tk_flat=2
      _quad([face+0.016,at-(ten ? 0.10 : 0.05),z-h+0.3],[face+0.016,at-(ten ? 0.10 : 0.05),z+h-0.3],[face+0.016,at+(ten ? 0.10 : 0.05),z+h-0.3],[face+0.016,at+(ten ? 0.10 : 0.05),z-h+0.3],[1.0,0.0,0.0],at>=100.0 ? CORAL() : (ten ? AMBER() : LINE()))
      _tk_flat=0
      if ten { _figure(to_str(int(at)),face+0.016,at+2.1,z,0.42,LINE()) }
   }
   ;; The slab behind the face, two buttresses and a coping.
   def f64 mid=0.5*(WALL_TOP+0.0),back=face-1.0
   _quad([face,0.0,z-h],[face,WALL_TOP,z-h],[back,WALL_TOP,z-h],[back,0.0,z-h],[0.0,0.0,-1.0],PALE(),WALL)
   _quad([face,0.0,z+h],[face,WALL_TOP,z+h],[back,WALL_TOP,z+h],[back,0.0,z+h],[0.0,0.0,1.0],PALE(),WALL)
   _quad([back,0.0,z-h],[back,WALL_TOP,z-h],[back,WALL_TOP,z+h],[back,0.0,z+h],[-1.0,0.0,0.0],PALE(),WALL)
   _quad([face,WALL_TOP,z-h],[face,WALL_TOP,z+h],[back,WALL_TOP,z+h],[back,WALL_TOP,z-h],[0.0,1.0,0.0],AMBER(),WALL)
   for s in [-1.0,1.0] {
      def f64 c=z+3.4*float(s)
      for e in [-0.4,0.4] { _quad([back,0.0,c+float(e)],[back-9.0,0.0,c+float(e)],[back-0.8,WALL_TOP-6.0,c+float(e)],[back,WALL_TOP-6.0,c+float(e)],[0.0,0.0,float(e)],STEEL(),WALL) }
      _quad([back-9.0,0.0,c-0.4],[back-9.0,0.0,c+0.4],[back-0.8,WALL_TOP-6.0,c+0.4],[back-0.8,WALL_TOP-6.0,c-0.4],[-1.0,0.06,0.0],TEAL(),WALL)
   }
   ;; The way to it.
   for x in [-135.0,-215.0,-295.0] { _word("UP",float(x),z,-1.0,0.0,0.54,0.026,LINE()) }
   for k in range(25) { def f64 x= -120.0-8.5*float(k) for s in [-1.0,1.0] { _paint(x-4.5,x,z+(h-0.2)*float(s)-0.08,z+(h-0.2)*float(s)+0.08,0.025,CORAL()) } }
}

;; ---- Suspension proving ground -------------------------------------------------------
;; Twelve lanes side by side, all driven west from x -240: height fields for
;; what a road does to a wheel, solid pieces for what a trail does.
def f64 LANE_X= -242.0
def f64 LANE_Z= -132.0
def f64 LANE_STEP=9.0

fn lanes() list {
   return ["WASHBOARD","WAVES","TWIST","BUMPS","POTHOLES","COBBLES","LOGS","ROCKS","MOGULS","STEPS","BANK","DROP"]
}

fn lane_spot(int i) list { "Start of a lane: x, z, yaw." return [LANE_X+5.0,LANE_Z-LANE_STEP*float(i),270.0] }

fn _noise(int a,int b) f64 {
   mut int h=(a*374761393+b*668265263+1274126177)&0x7fffffff
   h=((h^(h>>13))*1103515245)&0x7fffffff
   float((h>>8)&1023)/1023.0
}

fn _relief(int kind,f64 u,f64 s) f64 {
   ;; Height u metres along lane `kind`, s metres right of its middle.
   def f64 far=52.0
   def f64 fade=_ease(u/2.5)*_ease((far-u)/2.5)
   if kind==0 {
      ;; Corrugation whose pitch opens up: 0.7 m, then 1.1, then 1.7.
      def f64 pitch=u<16.8 ? 0.7 : (u<33.3 ? 1.1 : 1.7),deep=u<16.8 ? 0.022 : (u<33.3 ? 0.034 : 0.050),from=u<16.8 ? 0.0 : (u<33.3 ? 16.8 : 33.3)
      return fade*deep*(1.0-cos(PI2*(u-from)/pitch))
   }
   if kind==1 { return fade*(0.10+0.0055*u)*(1.0-cos(PI2*u/(4.2+0.09*u))) }
   if kind==2 { return fade*(0.05+0.0052*u)*(1.0+sin(PI2*u/5.2+(s>0.0 ? 0.0 : 0.5*PI2))*low(1.0,abs(s)*2.0)) }
   if kind==3 {
      ;; Rounded speed bumps, 5 cm to 26 cm.
      mut f64 y=0.0
      for i in range(8) { def f64 d=(u-5.0-6.0*float(i))/(0.42+0.06*float(i)) if abs(d)<1.0 { y=(0.05+0.03*float(i))*0.5*(1.0+cos(0.5*PI2*d)) } }
      return y
   }
   if kind==4 {
      ;; A raised road with holes in it, on one side or the other.
      mut f64 y=0.24*fade
      for i in range(11) {
         def f64 cu=5.0+4.1*float(i),cs=(i%3==2 ? 0.0 : (i%2==0 ? 0.95 : -0.95)),ru=0.55+0.05*float(i%5),rs=0.60
         def f64 du=(u-cu)/ru,ds=(s-cs)/rs,d=sqrt(du*du+ds*ds)
         if d<1.0 { y-=low(y,0.09+0.012*float(i))*_ease((1.0-d)*2.6) }
      }
      return y
   }
   if kind==5 {
      ;; Setts: a domed top on every stone.
      def int a=int(u/0.42),b=int((s+20.0)/0.42)
      def f64 du=u/0.42-float(a)-0.5,ds=(s+20.0)/0.42-float(b)-0.5
      return fade*(0.03+0.055*_noise(a,b))*high(0.0,1.0-2.6*(du*du+ds*ds))
   }
   if kind==7 {
      ;; Boulders: overlapping domes from a jittered grid.
      mut f64 y=0.0
      def int a=int(u/2.1),b=int((s+21.0)/2.1)
      for i in range(a-1,a+2) { for j in range(b-1,b+2) {
            def f64 cu=2.1*(float(i)+0.2+0.6*_noise(i,j)),cs=2.1*(float(j)+0.2+0.6*_noise(j+77,i))-21.0
            def f64 r=0.75+0.65*_noise(i+31,j),h=(0.14+0.36*_noise(i,j+53))*(0.35+0.65*low(1.0,u/30.0))
            def f64 du=(u-cu)/r,ds=(s-cs)/r,d=1.0-du*du-ds*ds
            if d>0.0 { y=high(y,h*sqrt(d)) }
         } }
      return fade*y
   }
   if kind==8 { return fade*0.30*(1.0-cos(PI2*u/6.4)*cos(PI2*s/5.6)) }
   0.0
}

fn _field(int kind,f64 x,f64 z,f64 step,int across) {
   ;; One lane as a smooth height field, seen exactly as it is felt.
   def int n=int(52.0/step+0.5),w=across+1
   def f64 half=3.6,b=PROVING_TOP,ds=2.0*half/float(across),du=52.0/float(n)
   def ptr h=f64buf_new((n+1)*w)
   for i in range(n+1) { for j in range(w) {
         ;; The outer edge comes down to the floor so a wheel can rejoin.
         def f64 s=float(j)*ds-half,rim=low(1.0,(half-abs(s))/0.35)
         write_f(h,i*w+j,_relief(kind,float(i)*du,s)*rim)
      } }
   for i in range(n) { for j in range(across) {
         mut list p=[],m=[]
         for k in [[0,0],[1,0],[1,1],[0,1]] {
            def int a=i+int(k[0]),c=j+int(k[1])
            def f64 y=read_f(h,a*w+c)
            def f64 su=(read_f(h,(a<n ? a+1 : a)*w+c)-read_f(h,(a>0 ? a-1 : a)*w+c))/(du*(a>0 && a<n ? 2.0 : 1.0))
            def f64 sv=(read_f(h,a*w+(c<across ? c+1 : c))-read_f(h,a*w+(c>0 ? c-1 : c)))/(ds*(c>0 && c<across ? 2.0 : 1.0))
            p=p.append([x-float(a)*du,b+y,z-(float(c)*ds-half)])
            m=m.append(_unit([su,1.0,sv]))
         }
         def f64 y=0.25*(float(p[0][1])+float(p[1][1])+float(p[2][1])+float(p[3][1]))-b
         def f64 lit=kind==5 || kind==7 ? 0.17+0.13*_noise(int(float(i)*du/0.42),int(float(j)*ds/0.42)) : 0.125+0.42*low(0.5,y)
         def int ink=kind==7 ? _ink(lit*1.15,lit*1.04,lit*0.90) : _ink(lit*0.95,lit,lit*1.10)
         for k in [0,2,1,0,3,2] { _corner(p[int(k)],m[int(k)],ink) }
         _face(p[0],p[2],p[1],ROAD) _face(p[0],p[3],p[2],ROAD)
      } }
   free(h)
}

fn _log(f64 x,f64 z,f64 r,f64 half,f64 turn,int ink) {
   ;; A half round trunk across the lane.
   def f64 c=cos(turn),s=sin(turn)
   for k in range(8) {
      def f64 a=PI2*0.5*float(k)/8.0,b=PI2*0.5*float(k+1)/8.0
      def f64 xa=r*cos(a),ya=0.03+r*sin(a),xb=r*cos(b),yb=0.03+r*sin(b)
      _quad([x+xa*c-half*s,ya,z-xa*s-half*c],[x+xb*c-half*s,yb,z-xb*s-half*c],[x+xb*c+half*s,yb,z-xb*s+half*c],[x+xa*c+half*s,ya,z-xa*s+half*c],[cos(0.5*(a+b))*c,sin(0.5*(a+b)),-cos(0.5*(a+b))*s],ink,ROAD)
   }
   for sd in [-1.0,1.0] { for k in range(8) {
         def f64 a=PI2*0.5*float(k)/8.0,b=PI2*0.5*float(k+1)/8.0,q=half*float(sd)
         _quad([x+q*s,0.03,z+q*c],[x+r*cos(a)*c+q*s,0.03+r*sin(a),z-r*cos(a)*s+q*c],[x+r*cos(b)*c+q*s,0.03+r*sin(b),z-r*cos(b)*s+q*c],[x+q*s-0.001,0.031,z+q*c],[s*float(sd),0.0,c*float(sd)],_ink(0.42,0.27,0.13),WALL)
      } }
}

fn _wedge(f64 x0,f64 x1,f64 z0,f64 z1,f64 y00,f64 y10,f64 y11,f64 y01,int ink) {
   ;; A slab with its own height at each corner, walls down to the floor.
   def a=[x0,y00,z0],b=[x1,y10,z0],c=[x1,y11,z1],d=[x0,y01,z1]
   _quad(a,b,c,d,[0.0,1.0,0.0],ink,ROAD)
   for e in [[a,b,0.0,-1.0],[b,c,1.0,0.0],[d,c,0.0,1.0],[a,d,-1.0,0.0]] {
      def p=e[0],q=e[1]
      if float(p[1])<0.05 && float(q[1])<0.05 { continue }
      _quad(p,q,[float(q[0]),0.0,float(q[2])],[float(p[0]),0.0,float(p[2])],[x1>x0 ? float(e[2]) : -float(e[2]),0.0,float(e[3])],PALE(),WALL)
   }
}

fn _proving(bool visible) {
   def b=plan.PROVING()
   _open_mesh()
   ;; Leave the height fields out of the flat mesh and collision tree.
   ;; Their rims meet the pad at grade, with no second face beneath them.
   def fields=[[0,0.10,4],[1,0.30,6],[2,0.30,8],[3,0.10,6],[4,0.13,40],[5,0.14,48],[7,0.18,36],[8,0.35,18]]
   def f64 east=LANE_X-4.0,west=east-52.0
   _plate(float(b[0]),west,float(b[2]),float(b[3]),PROVING_TOP,ROADS(),false)
   _plate(east,float(b[1]),float(b[2]),float(b[3]),PROVING_TOP,ROADS(),false)
   mut f64 edge=float(b[3])
   for e in fields {
      def f64 z=LANE_Z-LANE_STEP*float(e[0])
      _plate(west,east,z+3.6,edge,PROVING_TOP,ROADS(),false)
      edge=z-3.6
   }
   _plate(west,east,float(b[2]),edge,PROVING_TOP,ROADS(),false)
   for i in range(12) {
      def f64 z=LANE_Z-LANE_STEP*float(i)
      _word(lanes()[i],LANE_X+2.4,z,-1.0,0.0,0.20,0.036,LINE())
      for s in [-1.0,1.0] {
         for k in range(14) {
            def f64 x=LANE_X-4.0-4.0*float(k)
            _paint(x-2.4,x,z+4.4*float(s)-0.07,z+4.4*float(s)+0.07,0.036,i%2==0 ? TEAL() : AMBER())
         }
         _column(LANE_X-3.0,z+4.1*float(s),0.0,1.0,0.09,CORAL())
         _column(LANE_X-3.0,z+4.1*float(s),0.62,0.80,0.115,LINE(),0)
      }
   }
   if visible { _close_mesh() }
   for e in fields {
      _open_mesh()
      _field(int(e[0]),LANE_X-4.0,LANE_Z-LANE_STEP*float(e[0]),float(e[1]),int(e[2]))
      if visible { _close_mesh() }
   }
   _open_mesh()
   ;; Logs: square on, then slanted, getting thicker.
   for i in range(12) { _log(LANE_X-8.0-4.0*float(i),LANE_Z-LANE_STEP*6.0,0.09+0.021*float(i),3.4,i<5 ? 0.0 : (i%2==0 ? 0.42 : -0.42),_ink(0.23,0.135,0.065)) }
   ;; Steps up, a deck, and steps down: 12 cm to 26 cm risers.
   mut f64 y=0.02,x=LANE_X-6.0
   def f64 sz=LANE_Z-LANE_STEP*9.0
   for i in range(7) {
      def f64 rise=0.12+0.022*float(i),run=1.9+0.1*float(i)
      y+=rise
      _block(x-0.5*run,0.5*y,sz,0.5*run,0.5*y,3.6,i%2==0 ? PALE() : STEEL(),ROAD)
      _paint(x-0.16,x-0.02,sz-3.6,sz+3.6,y+0.012,AMBER())
      x-=run
   }
   _block(x-4.0,0.5*y,sz,4.0,0.5*y,3.6,ROADS(),ROAD)
   x-=8.0
   for i in range(4) { y-=0.27 _block(x-0.9,0.5*y,sz,0.9,0.5*y,3.6,i%2==0 ? STEEL() : PALE(),ROAD) x-=1.8 }
   ;; Bank: 12, 22, 32 and 40 degrees across, joined by twisting pieces.
   def f64 bz=LANE_Z-LANE_STEP*10.0
   mut f64 last=0.0,at=LANE_X-5.0
   for deg in [12.0,22.0,32.0,40.0,0.0] {
      def f64 tall=6.6*sin(float(deg)*PI2/360.0)
      for k in range(10) {
         def f64 p=last+(tall-last)*_ease(0.1*float(k)),q=last+(tall-last)*_ease(0.1*float(k+1))
         _wedge(at-0.6*float(k),at-0.6*float(k+1),bz-3.4,bz+3.2,0.03+p,0.03+q,0.03,0.03,k%2==0 ? ROADS() : DARK())
      }
      at-=6.0
      if float(deg)>0.0 {
         _wedge(at,at-4.5,bz-3.4,bz+3.2,0.03+tall,0.03+tall,0.03,0.03,ROADS())
         _word(to_str(int(float(deg)))+"o",at-2.0,bz+3.72,-1.0,0.0,0.085,0.036,LINE())
         at-=4.5
      }
      last=tall
   }
   ;; Drops: a ramp up, then ledges of 0.4, 0.7 and 1.1 m.
   def f64 dz=LANE_Z-LANE_STEP*11.0
   _wedge(LANE_X-5.0,LANE_X-17.0,dz-3.4,dz+3.4,0.03,2.2,2.2,0.03,ROADS())
   mut f64 top=2.2,dx=LANE_X-17.0
   for ledge in [0.0,0.4,0.7] {
      top-=float(ledge)
      _block(dx-4.0,0.5*top,dz,4.0,0.5*top,3.4,ROADS(),ROAD)
      _paint(dx-7.95,dx-7.6,dz-3.4,dz+3.4,top+0.014,CORAL())
      dx-=8.0
   }
   if visible { _close_mesh() }
}

fn variant() int { _layout }

fn altitude() f64 { 34.0+float((_layout*7)%13) }

;; The access ramp joins the outside of the return bend. Stop both at
;; their exact intersection, then sweep one road between the two curbs.
def f64 SKY_X= -94.0
def f64 SKY_W=5.7
def f64 SKY_Z= -300.0
def f64 SLAB=0.56

fn sky_spot() list { "Approach to the sky circuit: x, z, yaw." return [SKY_X,-121.0,0.0] }

fn _deck(list l,list r,list next_r,list next_l) {
   def down=[0.0,-1.0,0.0]
   _quad(l,r,next_r,next_l,[0.0,1.0,0.0],ROADS(),ROAD)
   _quad(_mad(l,down,SLAB),_mad(r,down,SLAB),_mad(next_r,down,SLAB),_mad(next_l,down,SLAB),down,STEEL(),WALL)
}

;; Cross-section from the road, over the crash barrier and down the
;; outside to the bevel under the slab. The two barriers taper together
;; at the fork so their ends have no exposed faces.
fn _rim_section(list p,list out,f64 width) list {
   def up=[0.0,1.0,0.0],q=_mad(p,out,width)
   return [p,_mad(p,up,0.76),_mad(q,up,0.76),_mad(q,up,0.10),_mad(q,up,-0.36),_mad(p,up,-SLAB)]
}

fn _girder(list p,list out) list {
   def under=_mad(p,[0.0,-1.0,0.0],SLAB)
   def foot=_mad(under,[0.0,-1.0,0.0],0.46)
   return [_mad(under,out,-1.10),_mad(foot,out,-1.30),_mad(foot,out,-1.92),_mad(under,out,-2.12)]
}

fn _sky_edge(list p,list q,list a,list b,int k,bool tip=false) {
   def up=[0.0,1.0,0.0],down=[0.0,-1.0,0.0],inside=_mad([0.0,0.0,0.0],a,-1.0)
   def u=_rim_section(p,a,0.32),v=_rim_section(q,b,tip ? 0.0 : 0.32)
   _quad(u[0],v[0],v[1],u[1],inside,k%8<4 ? TEAL() : LINE(),WALL)
   _quad(u[1],v[1],v[2],u[2],up,AMBER(),WALL)
   _quad(u[2],v[2],v[3],u[3],a,TEAL(),WALL)
   _quad(u[3],v[3],v[4],u[4],a,DARK(),WALL)
   _quad(u[4],v[4],v[5],u[5],_mad(a,down,1.0),AMBER(),WALL)
   ;; Sloped webs and a narrow flange below each edge. At the merge
   ;; only the two outside beams continue around the shared deck.
   def g=_girder(p,a),h=_girder(q,b)
   _quad(g[0],h[0],h[1],g[1],a,TEAL(),WALL)
   _quad(g[1],h[1],h[2],g[2],down,DARK(),WALL)
   _quad(g[2],h[2],h[3],g[3],inside,TEAL(),WALL)
   if tip { _quad(h[0],h[1],h[2],h[3],_sub(q,p),AMBER(),WALL) }
   _stripe(p,q,a,b,up,up,-0.44,-0.26,-0.44,-0.26,LINE())
}

fn _pier(list p) {
   def f64 x=float(p[0]),z=float(p[2]),y=float(p[1])-SLAB
   if y<3.0 { return }
   def f64 turn=atan2(-float(p[4]),float(p[3]))
   _column(x,z,0.0,y-0.60,0.72,PALE())
   _column(x,z,0.0,0.52,1.16,DARK(),WALL,12,true)
   _column(x,z,0.52,0.78,0.88,AMBER(),WALL,12,true)
   _block(x,y-0.46,z,5.25,0.24,0.54,TEAL(),WALL,turn)
   _block(x,y-0.84,z,3.35,0.14,0.48,DARK(),WALL,turn)
   _block(x,y-1.10,z,1.65,0.12,0.48,AMBER(),WALL,turn)
}

;; Each station stores centre x,y,z and the horizontal right vector x,z.
fn _span(list a,list b,int k,int tip=0) {
   def up=[0.0,1.0,0.0]
   def ra=[float(a[3]),0.0,float(a[4])],rb=[float(b[3]),0.0,float(b[4])]
   def al=_mad(a,ra,-SKY_W),ar=_mad(a,ra,SKY_W),bl=_mad(b,rb,-SKY_W),br=_mad(b,rb,SKY_W)
   _deck(al,ar,br,bl)
   _sky_edge(al,bl,[-float(a[3]),0.0,-float(a[4])],[-float(b[3]),0.0,-float(b[4])],k,tip<0)
   _sky_edge(ar,br,ra,rb,k,tip>0)
   if k%4==0 { _stripe(a,b,ra,rb,up,up,-0.09,0.09,-0.09,0.09,LINE()) }
   if k%12==6 { _pier(a) }
}

fn _sky_join(f64 h,f64 r,f64 angle,list end) {
   def right=[1.0,0.0,0.0]
   mut list out=[-float(end[3]),0.0,-float(end[4])]
   mut list l=_mad(end,out,SKY_W)
   def tip=_mad(end,out,-SKY_W)
   mut list e=[SKY_X+SKY_W,h,tip[2]]
   def corner=[SKY_X+SKY_W,h,l[2]]
   _deck(l,tip,e,corner)
   _sky_edge(e,corner,right,right,0)
   e=corner
   for i in range(1,21) {
      def f64 a=angle*float(20-i)/20.0
      def n=[-cos(a),0.0,sin(a)]
      def q=[SKY_X-r+(r-SKY_W)*cos(a),h,SKY_Z+(r-SKY_W)*sin(a)]
      def b=[SKY_X+SKY_W,h,q[2]]
      _deck(l,e,b,q)
      _sky_edge(l,q,out,n,i)
      _sky_edge(e,b,right,right,i)
      if i%4==0 {
         def up=[0.0,1.0,0.0]
         _stripe(e,b,right,right,up,up,-SKY_W-0.09,-SKY_W+0.09,-SKY_W-0.09,-SKY_W+0.09,LINE())
      }
      out=n l=q e=b
   }
   _pier([SKY_X-1.6,h,SKY_Z+12.0,1.0,0.0])
}

fn _sky(bool visible) {
   def f64 x=SKY_X,h=altitude(),r=39.0+float((_layout*11)%24)
   def f64 length=132.0+float((_layout*17)%47)
   ;; The outer arc of radius r+w meets the ramp's left edge at x-w.
   def f64 reach=sqrt(4.0*r*SKY_W),angle=atan2(reach,r-SKY_W)
   def f64 run= -140.0-SKY_Z-reach
   ;; The slalom pad now runs under the sky approach. Bridge only the
   ;; metre between the two pads, with a matching height at each end.
   _quad([x-SKY_W,APRON,-122.0],[x+SKY_W,APRON,-122.0],[x+SKY_W,SLALOM,-123.0],[x-SKY_W,SLALOM,-123.0],[0.0,1.0,0.0],ROADS(),ROAD)
   _word("SKY",x,-129.0,0.0,-1.0,0.58,0.043,LINE())
   mut list prev=[x,SLALOM,-140.0,1.0,0.0]
   for sd in [-1.0,1.0] {
      def out=[float(sd),0.0,0.0]
      def u=_rim_section(_mad(prev,out,SKY_W),out,0.32)
      _quad(u[1],u[2],u[4],u[5],[0.0,0.0,1.0],AMBER(),WALL)
   }
   for i in range(1,81) {
      ;; Always sample the crest itself. Changing the bend radius only
      ;; changes the length of the flat apron after the climb.
      def f64 distance=i<=76 ? 120.0*float(i)/76.0 : 120.0+(run-120.0)*float(i-76)/4.0
      def p=[x,SLALOM+(h-SLALOM)*_ease(distance/120.0),-140.0-distance,1.0,0.0]
      _span(prev,p,i,i==80 ? -1 : 0)
      prev=p
   }
   def f64 bend=6.0+float((_layout*5)%9)
   prev=[x,h,SKY_Z,1.0,0.0]
   for j in range(4) {
      if visible { _close_mesh() _open_mesh() }
      for i in range(1,81) {
         def f64 t=float(i)/80.0,a=(j==3 ? PI2*0.5-angle : PI2*0.5)*t
         mut list p=[]
         if j==0 { p=[x,h,SKY_Z-length*t,1.0,0.0] }
         if j==1 { p=[x-r+r*cos(a),h+6.0*sin(a)*sin(a),SKY_Z-length-r*sin(a),cos(a),-sin(a)] }
         if j==2 {
            def f64 offset=bend*sin(a)*sin(a)*sin(2.0*a)
            def f64 slope=bend*PI2*(cos(2.0*a)-cos(4.0*a))*0.5/length
            def f64 inv=1.0/sqrt(1.0+slope*slope)
            p=[x-2.0*r+offset,h+float(3+_layout%6)*sin(2.0*a)*sin(2.0*a),SKY_Z-length*(1.0-t),-inv,inv*slope]
         }
         if j==3 { p=[x-r-r*cos(a),h,SKY_Z+r*sin(a),-cos(a),sin(a)] }
         _span(prev,p,i,j==3 && i==80 ? 1 : 0)
         prev=p
      }
      if j==0 { _word("START",x,SKY_Z-12.0,0.0,-1.0,0.43,h+0.04,LINE()) }
   }
   _sky_join(h,r,angle,prev)
}

fn regenerate(bool visible=true) {
   ;; Drop only meshes owned by this course. In-flight draws can retire
   ;; after submission. The common material remains live across layouts.
   for c in _tk_chunks { _=gfx.mesh_retire(c[0]) }
   _tk_chunks=[]
   if _tk_tree { tri.destroy(_tk_tree) _tk_tree=0 }
   if _tk_line { free(_tk_line) _tk_line=0 }
   _tk_n=0 _tk_near=0 _tk_start= -1.0
   _layout+=1
   prepare(visible)
}

;; ---- Life of the track -------------------------------------------------------------------------
fn tree() ptr { _tk_tree }

fn GLASSY() int { _ink(0.075,0.125,0.165) }

;; ---- The prototype city ------------------------------------------------------------
;; Five by four blocks of plain towers to swing between with the grapple:
;; 24 m blocks, 12 m streets, the tallest near the middle. Beams and
;; bridges cross the streets so there is always something overhead to hook.
fn _outline(f64 x,f64 z,f64 hx,f64 hz,f64 r,int bays,int arc=4) list {
   ;; A rounded rectangle, points in order with their outward normals:
   ;; [x, z, nx, nz]. `bays` splits each straight side.
   mut list out=[]
   for q in range(4) {
      def f64 a0=0.25*PI2*float(q),c=cos(a0),s=sin(a0)
      ;; The side facing (c,s), walked toward the next one.
      def f64 deep=q%2==0 ? hx : hz,wide=(q%2==0 ? hz : hx)-r
      for i in range(bays) {
         def f64 t=wide*(2.0*float(i)/float(bays)-1.0)
         out=out.append([x+c*deep-s*t,z+s*deep+c*t,c,s])
      }
      for k in range(arc) {
         def f64 a=a0+0.25*PI2*float(k)/float(arc)
         out=out.append([x+c*(deep-r)-s*wide+r*cos(a),z+s*(deep-r)+c*wide+r*sin(a),cos(a),sin(a)])
      }
   }
   out
}

fn _circle(f64 x,f64 z,f64 r,int n) list {
   mut list out=[]
   for i in range(n) { def f64 a=PI2*float(i)/float(n) out=out.append([x+r*cos(a),z+r*sin(a),cos(a),sin(a)]) }
   out
}

fn _at(list p,f64 y,f64 grow) list { return [float(p[0])+grow*float(p[2]),y,float(p[1])+grow*float(p[3])] }

fn _skin(list plan,f64 y0,f64 y1,f64 grow,int ink,int owner=0,int glass=0,f64 grow1= -99.0) {
   ;; The wall over an outline. With `glass` each pane gets its own tone.
   def f64 top=grow1< -98.0 ? grow : grow1
   for i in range(plan.len) {
      def p=plan[i],q=plan[(i+1)%plan.len]
      def f64 lean=(grow-top)/high(1e-6,y1-y0)
      def n0=_unit([p[2],lean,p[3]]),n1=_unit([q[2],lean,q[3]])
      mut int tone=ink
      if glass!=0 {
         def f64 k=_noise(i*7+glass,int(y0*10.0)+glass*31)
         tone=k>0.93 ? _ink(0.62,0.50,0.30) : _ink(0.055+0.05*k,0.095+0.075*k,0.13+0.10*k)
      }
      _quad(_at(p,y0,grow),_at(p,y1,top),_at(q,y1,top),_at(q,y0,grow),[float(p[2])+float(q[2]),lean,float(p[3])+float(q[3])],tone,owner,true,n0,n1)
   }
}

fn _cap(list plan,f64 y,f64 grow,f64 way,int ink,int owner=0) {
   mut f64 x=0.0,z=0.0
   for p in plan { x+=float(p[0])/float(plan.len) z+=float(p[1])/float(plan.len) }
   for i in range(plan.len) { def m=[x,y,z] _quad(m,_at(plan[i],y,grow),_at(plan[(i+1)%plan.len],y,grow),m,[0.0,way,0.0],ink,owner) }
}

fn _rim(list plan,f64 y,f64 grow0,f64 grow1,f64 way,int ink) {
   ;; The flat ring between two outlines.
   for i in range(plan.len) {
      def p=plan[i],q=plan[(i+1)%plan.len]
      _quad(_at(p,y,grow0),_at(p,y,grow1),_at(q,y,grow1),_at(q,y,grow0),[0.0,way,0.0],ink)
   }
}

fn _ledge(list plan,f64 y0,f64 y1,f64 grow,int ink) {
   _skin(plan,y0,y1,grow,ink) _rim(plan,y1,0.0,grow,1.0,ink) _rim(plan,y0,0.0,grow,-1.0,ink)
}

fn _storeys(list bays,list edge,f64 y0,f64 y1,int kind,int skin,int seed) {
   ;; Glass with a sill at every floor. The last bit of wall is solid.
   def int n=int((y1-y0-0.5)/3.6)
   def f64 step=(y1-y0-0.9)/float(n),sill=kind==1 ? 0.24 : 0.95
   for i in range(n) {
      def f64 y=y0+step*float(i)
      _ledge(edge,y,y+sill,kind==1 ? 0.07 : 0.16,skin)
      _skin(bays,y+sill,y+step,0.0,skin,0,seed+i)
   }
   _ledge(edge,y1-0.9,y1,0.20,skin)
}

fn _fins(list bays,f64 y0,f64 y1,f64 deep,int ink) {
   ;; Straight fins on every bay line, from sill to crown.
   for p in bays {
      def f64 nx=float(p[2]),nz=float(p[3])
      if abs(nx)<0.999 && abs(nz)<0.999 { continue }
      _block(float(p[0])+0.5*deep*nx,0.5*(y0+y1),float(p[1])+0.5*deep*nz,abs(nx)>0.5 ? 0.5*deep : 0.09,0.5*(y1-y0),abs(nx)>0.5 ? 0.09 : 0.5*deep,ink)
   }
}

fn _crown(f64 x,f64 z,f64 half,list edge,f64 y,int skin,int accent,bool mast) {
   ;; Parapet with a coloured cap line, a set back plant room, a mast.
   _skin(edge,y,y+1.0,0.06,skin,WALL) _skin(edge,y,y+1.0,-0.24,skin)
   for i in range(edge.len) {
      def p=edge[i],q=edge[(i+1)%edge.len]
      _quad(_at(p,y+1.0,-0.24),_at(p,y+1.0,0.06),_at(q,y+1.0,0.06),_at(q,y+1.0,-0.24),[0.0,1.0,0.0],accent,WALL)
   }
   _ledge(edge,y+0.62,y+0.92,0.12,accent)
   def room=_outline(x-half*0.18,z+half*0.12,half*0.42,half*0.34,0.35,1,3)
   _skin(room,y,y+2.3,0.0,DARK(),WALL) _cap(room,y+2.3,0.0,1.0,STEEL(),WALL)
   for k in range(4) { _ledge(room,y+0.45+0.45*float(k),y+0.60+0.45*float(k),0.05,STEEL()) }
   if mast {
      _column(x+half*0.45,z-half*0.4,y,y+9.0,0.16,STEEL(),WALL,10) _column(x+half*0.45,z-half*0.4,y+9.0,y+13.5,0.07,accent,0,8)
      _block(x+half*0.45,y+13.6,z-half*0.4,0.14,0.14,0.14,CORAL())
   }
}

fn _tower(f64 x,f64 z,f64 half,f64 h,int kind,int accent,f64 base=0.14) {
   ;; Lobby, one to three shafts set back on terraces, crown. kind: 0 sills,
   ;; 1 glass with fins, 2 round.
   def int skin=kind==1 ? _ink(0.40,0.43,0.46) : (kind==2 ? _ink(0.66,0.65,0.62) : _ink(0.58,0.565,0.53)),seed=int(x*3.0+z*7.0+900.0)
   def int bays=int(high(3.0,half*2.0/2.5)),tiers=h-base>54.0 ? 3 : (h-base>30.0 ? 2 : 1)
   def f64 lobby=base+4.6
   mut f64 y=lobby,r=half
   ;; The lobby stands back behind its columns under a canopy.
   def foot=kind==2 ? _circle(x,z,half-1.1,24) : _outline(x,z,half-1.1,half-1.1,1.2,bays)
   _skin(foot,base,lobby,0.0,skin,WALL,seed+77)
   def edge0=kind==2 ? _circle(x,z,half,28) : _outline(x,z,half,half,1.6,1)
   if kind==2 { for k in range(12) { def f64 a=PI2*(float(k)+0.5)/12.0 _column(x+(half-0.45)*cos(a),z+(half-0.45)*sin(a),base,lobby,0.24,skin,WALL,10) } }
   else { for a in [-1.0,1.0] { for k in range(4) {
            def f64 t=(float(k)-1.5)*(half-1.7)/1.5
            _column(x+float(a)*(half-0.5),z+t,base,lobby,0.24,skin,WALL,10) _column(x+t,z+float(a)*(half-0.5),base,lobby,0.24,skin,WALL,10)
         } } }
   _cap(edge0,lobby,0.0,-1.0,skin,WALL)
   _ledge(edge0,lobby-0.32,lobby+0.10,0.42,accent)
   for i in range(tiers) {
      def f64 top=i==tiers-1 ? h : base+(h-base)*(tiers==2 ? 0.64 : (i==0 ? 0.46 : 0.78))
      def list cells=kind==2 ? _circle(x,z,r,30) : _outline(x,z,r,r,1.6,bays)
      def list edge=kind==2 ? _circle(x,z,r,30) : _outline(x,z,r,r,1.6,1)
      ;; The collision wall is the glass line, and not seen.
      for k in range(edge.len) {
         def list p=edge[k]
         def list q=edge[(k+1)%edge.len]
         _quad(_at(p,y,0.0),_at(p,top,0.0),_at(q,top,0.0),_at(q,y,0.0),[float(p[2])+float(q[2]),0.0,float(p[3])+float(q[3])],skin,WALL,false)
      }
      _storeys(cells,edge,y,top,kind,skin,seed+40*i)
      if kind==1 { _fins(cells,y,top,0.30,skin) }
      _cap(edge,top,0.0,1.0,_ink(0.30,0.305,0.31),WALL)
      if i<tiers-1 { _skin(edge,top,top+0.9,0.10,skin,WALL) _skin(edge,top,top+0.9,-0.12,skin) _rim(edge,top+0.9,-0.12,0.10,1.0,accent) }
      else { _crown(x,z,r,edge,top,skin,accent,h>48.0) }
      y=top r=r*0.80
   }
}

;; One floor of a modern tower: its outline at height share t.
fn _floor(int form,f64 x,f64 z,f64 half,f64 t) list {
   mut f64 turn=0.0,wide=1.0
   mut list plan=[]
   if form==0 {
      ;; A soft square that twists a quarter turn on its way up.
      turn=1.30*t wide=1.0-0.20*t
      plan=_outline(0.0,0.0,half*0.80*wide,half*0.80*wide,half*0.24,2,3)
   } elif form==1 {
      ;; Round, swelling a third of the way up and drawn in at the top.
      def f64 u=(t-0.34)/0.66
      wide=t<0.34 ? 0.86+0.14*sin(0.25*PI2*t/0.34) : 1.0-0.52*u*u
      plan=_circle(0.0,0.0,half*wide,24)
   } else {
      ;; A slim lens, sides leaning gently in.
      wide=1.0-0.16*t
      plan=_outline(0.0,0.0,half*wide,half*0.66*wide,half*0.52*wide,2,4)
   }
   def f64 c=cos(turn),s=sin(turn)
   mut list out=[]
   for i in range(plan.len) {
      def list q=plan[i]
      def f64 a=float(q[0]),b=float(q[1]),m=float(q[2]),n=float(q[3])
      out=out.append([x+c*a-s*b,z+s*a+c*b,c*m-s*n,s*m+c*n])
   }
   out
}

fn _modern(f64 x,f64 z,f64 half,f64 h,int form,int accent,f64 base=0.14) {
   ;; Curved towers: a glass skin from floor to floor, one thin bright slab
   ;; edge at each, and a top cut on the slant or closed by a cap.
   def int white=_ink(0.70,0.70,0.68),n=int((h-base-5.0)/3.8),seed=int(x*5.0+z*3.0+700.0)
   def f64 lobby=base+5.0,step=(h-lobby)/float(n)
   def list foot=_floor(form,x,z,half-1.3,0.0)
   def list first=_floor(form,x,z,half,0.0)
   _skin(foot,base,lobby,0.0,white,WALL,seed+77)
   for i in range(0,first.len,2) { def list q=first[i] _column(float(q[0])-0.45*float(q[2]),float(q[1])-0.45*float(q[3]),base,lobby,0.20,white,WALL,10) }
   _cap(first,lobby,0.0,-1.0,white,WALL)
   for i in range(n) {
      def f64 y=lobby+step*float(i)
      def list a=_floor(form,x,z,half,float(i)/float(n))
      def list b=_floor(form,x,z,half,float(i+1)/float(n))
      _ledge(a,y-0.16,y+0.16,0.34,i==0 ? accent : white)
      for k in range(a.len) {
         def int m=(k+1)%a.len
         def list p=a[k]
         def list q=a[m]
         def list u=b[k]
         def list v=b[m]
         def f64 g=_noise(k*7+seed,i*31+form)
         def int tone=g>0.94 ? _ink(0.62,0.50,0.30) : _ink(0.060+0.05*g,0.115+0.075*g,0.155+0.10*g)
         _quad(_at(p,y,0.0),_at(u,y+step,0.0),_at(v,y+step,0.0),_at(q,y,0.0),[float(p[2])+float(q[2]),0.0,float(p[3])+float(q[3])],tone,WALL,true,[p[2],0.0,p[3]],[q[2],0.0,q[3]])
      }
   }
   def list top=_floor(form,x,z,half,1.0)
   _ledge(top,h-0.16,h+0.16,0.34,accent)
   _cap(top,h,0.0,1.0,_ink(0.30,0.305,0.31),WALL)
   ;; The crown: a glass screen that rises to one side.
   def f64 lift=form==1 ? 2.2 : 5.5
   for k in range(top.len) {
      def list p=top[k]
      def list q=top[(k+1)%top.len]
      def f64 hp=h+0.8+lift*0.5*(1.0+(float(p[0])-x)/half),hq=h+0.8+lift*0.5*(1.0+(float(q[0])-x)/half)
      def list out=[float(p[2])+float(q[2]),0.0,float(p[3])+float(q[3])]
      def list back=[-float(out[0]),0.0,-float(out[2])]
      _quad(_at(p,h+0.16,0.0),_at(p,hp,0.0),_at(q,hq,0.0),_at(q,h+0.16,0.0),out,_ink(0.08,0.15,0.20),WALL,true)
      _quad(_at(p,h,-0.18),_at(p,hp,-0.18),_at(q,hq,-0.18),_at(q,h,-0.18),back,white)
      _quad(_at(p,hp,-0.18),_at(p,hp,0.0),_at(q,hq,0.0),_at(q,hq,-0.18),[0.0,1.0,0.0],white,WALL)
   }
   def list core=_circle(x,z,half*0.26,16)
   _skin(core,h,h+2.0,0.0,DARK(),WALL) _cap(core,h+2.0,0.0,1.0,STEEL(),WALL)
   if h>48.0 { _column(x,z,h+2.0,h+13.0,0.13,white,WALL,10) _block(x,h+13.1,z,0.14,0.14,0.14,CORAL()) }
}

;; A call button: a round foot, a waisted post, a tilted-edge head with a
;; bright collar and a domed cap to press.
fn _call(f64 x,f64 z) {
   _skin(_circle(x,z,0.46,28),0.0,0.07,0.0,DARK(),WALL,0,-0.05) _cap(_circle(x,z,0.41,28),0.07,0.0,1.0,DARK(),WALL)
   _skin(_circle(x,z,0.41,28),0.07,0.085,0.0,TEAL(),0,0,-0.03)
   _rim(_circle(x,z,0.38,28),0.085,-0.30,0.0,1.0,TEAL())
   def post=_circle(x,z,0.15,24)
   _skin(post,0.07,0.24,0.09,DARK(),WALL,0,0.0) _skin(post,0.24,0.80,0.0,DARK(),WALL) _skin(post,0.80,0.96,0.0,DARK(),WALL,0,0.16)
   def head=_circle(x,z,0.31,32)
   _skin(head,0.96,1.10,0.0,LINE(),WALL) _skin(head,1.10,1.135,0.0,LINE(),0,0,-0.035) _cap(head,1.135,-0.035,1.0,LINE(),WALL)
   _skin(_circle(x,z,0.215,32),1.135,1.165,0.0,AMBER(),0,0,-0.012) _rim(_circle(x,z,0.203,32),1.165,-0.05,0.0,1.0,AMBER())
   ;; The cap: five rings of a dome.
   def cap=_circle(x,z,0.17,28)
   mut f64 y=1.15,g=0.0
   for k in range(1,6) {
      def f64 a=0.25*PI2*float(k)/5.0,y1=1.15+0.10*sin(a),g1=0.17*(low(1.0,cos(a)+0.02)-1.0)
      _skin(cap,y,y1,g,CORAL(),0,0,g1)
      y=y1 g=g1
   }
}

fn _between(f64 along) bool {
   ;; Clear of the junctions and their crossings, along a street.
   def f64 at=along-36.0*float(int((along+18.0)/36.0))
   abs(at)>10.4
}

fn _pair(int i,int j) bool { "Two slim towers stand on this block." !(i==2 && j==2) && ((i*7+j*13+i*j*3)%11)%4==3 }

fn _toward_pair(bool near,bool far) f64 {
   ;; The slim towers stand on opposite corners: a link to them leaves the
   ;; middle of the street for the one that faces it.
   far ? -3.4 : (near ? 3.4 : 0.0)
}

fn restore_street(dict body,ptr q) bool {
   "Recover an on-foot spawn caught between the backup bed and the street."
   def f64 y=float(body["y"]),x=float(body["x"]),z=float(body["z"])
   if !_tk_tree || y>=0.188 || y< -0.10 || x<82.2 { return false }
   def c=plan.CITY()
   if x>float(c[1]) || z<float(c[2]) || z>float(c[3]) { return false }
   if x<float(c[0]) && (z< -4.0 || z>8.0) { return false }
   ;; Query from above the pavement so the underside cannot win.
   if !cast.ray(q,_tk_tree,x,0.40,z,0.0,-0.41,0.0) || cast.owner(q)!=ROAD || cast.normal(q,1)<0.95 { return false }
   def f64 top=0.40-0.41*cast.fraction(q)+0.180001
   if top<=y || cast.capsule(q,_tk_tree,x,top,z,0.0,0.002,0.0,0.18,1.42) { return false }
   body["y"]=top body["vy"]=high(0.0,float(body.get("vy",0.0)))
   body["ground"]=true
   true
}

fn _city(bool visible) {
   def c=plan.CITY()
   _open_mesh()
   _plate(float(c[0]),float(c[1]),float(c[2]),float(c[3]),0.008,ROADS(),false)
   ;; Finish the approach flush with the road. No vertical lip at x0.
   def f64 edge=float(c[0])
   _plate(82.2,edge-2.0,-4.0,8.0,0.03,ROADS(),false)
   _quad([edge-2.0,0.03,-4.0],[edge,0.008,-4.0],[edge,0.008,8.0],[edge-2.0,0.03,8.0],[0.0,1.0,0.0],ROADS(),ROAD)
   _word("CITY",97.0,2.0,1.0,0.0,0.62,0.046,LINE())
   for i in range(5) {
      ;; Centre dashes along the streets, both ways.
      for k in range(25) {
         def f64 x=118.0+7.4*float(k)
         if _between(x+1.7-118.0) { _paint(x,x+3.4,-70.0+36.0*float(i)-0.07,-70.0+36.0*float(i)+0.07,0.03,LINE()) }
      }
   }
   for i in range(6) { for k in range(20) {
         def f64 x=118.0+36.0*float(i),z= -72.0+7.4*float(k)
         if _between(z+1.7+70.0) { _paint(x-0.07,x+0.07,z,z+3.4,0.032,LINE()) }
      } }
   ;; Zebra crossings where the streets meet.
   for i in range(6) { for j in range(5) {
         def f64 x=118.0+36.0*float(i),z= -70.0+36.0*float(j)
         for sd in [-1.0,1.0] { for k in range(9) {
               def f64 t= -4.4+1.1*float(k)
               ;; Only where a street goes on; the way in from the track is one.
               def f64 cx=x+6.7*float(sd),cz=z+6.7*float(sd)
               if (cx>float(c[0])+2.0 && cx<float(c[1])-2.0) || (i==0 && j==2) { _paint(cx-1.2,cx+1.2,z+t-0.28,z+t+0.28,0.034,LINE()) }
               if cz>float(c[2])+2.0 && cz<float(c[3])-2.0 { _paint(x+t-0.28,x+t+0.28,cz-1.2,cz+1.2,0.034,LINE()) }
            } }
      } }
   if visible { _close_mesh() }
   for i in range(5) { for j in range(4) {
         _open_mesh()
         def f64 x=136.0+36.0*float(i),z= -52.0+36.0*float(j)
         def int n=(i*7+j*13+i*j*3)%11 ; _pair() reads the same number
         def kerb=_outline(x,z,12.0,12.0,2.2,1,5)
         _skin(kerb,0.0,0.14,0.0,_ink(0.44,0.44,0.43),ROAD) _cap(kerb,0.14,0.0,1.0,PALE(),ROAD)
         _tk_flat=2
         _rim(kerb,0.145,-0.34,0.0,1.0,_ink(0.72,0.71,0.68))
         _tk_flat=0
         ;; A street lamp at two of the corners.
         for a in [-1.0,1.0] {
            def f64 lx=x+10.9*float(a),lz=z-10.9*float(a)
            _column(lx,lz,0.14,6.2,0.075,DARK(),WALL,8)
            _block(lx+0.75*float(a),6.2,lz,0.85,0.05,0.10,DARK()) _block(lx+1.35*float(a),6.13,lz,0.30,0.035,0.13,_ink(0.98,0.93,0.78))
         }
         ;; Taller toward the middle.
         def f64 dx=(float(i)-2.0)/2.0,dz=(float(j)-1.5)/1.5
         def f64 rise=high(0.0,1.0-0.5*(dx*dx+dz*dz))
         def f64 h=13.0+52.0*rise*rise+float(n)*1.55
         def int hue=(i+2*j)%3==0 ? TEAL() : ((i+2*j)%3==1 ? CORAL() : AMBER())
         if i==2 && j==2 {
            ;; An open square: low steps and four masts tied by a ring beam.
            for k in range(3) { _block(x,0.14+0.2*float(k)+0.1,z,6.0-1.5*float(k),0.10,6.0-1.5*float(k),k%2==0 ? STEEL() : PALE(),WALL) }
            for a in [-1.0,1.0] {
               for b in [-1.0,1.0] { _column(x+10.6*float(a),z+10.6*float(b),0.14,24.0,0.34,TEAL()) }
               _block(x,24.0,z+10.6*float(a),11.2,0.32,0.32,TEAL(),WALL)
               _block(x+10.6*float(a),24.0,z,0.32,0.32,10.2,TEAL(),WALL)
            }
         } elif n%4==3 {
            ;; Two slimmer towers on one podium.
            def deck=_outline(x,z,10.6,10.6,1.8,8),line=_outline(x,z,10.6,10.6,1.8,1)
            _skin(deck,0.14,3.6,0.0,STEEL(),WALL,7) _ledge(line,3.4,4.3,0.16,_ink(0.58,0.565,0.53)) _skin(line,3.6,4.3,0.0,STEEL(),WALL) _cap(line,4.3,0.0,1.0,_ink(0.36,0.37,0.37),WALL)
            _tower(x-4.9,z-4.9,4.6,h,1,hue,4.3) _tower(x+4.9,z+4.9,4.6,4.3+(h-4.3)*0.62,0,hue,4.3)
         } elif (i+j*2)%3==0 { _modern(x,z,9.4,h+6.0,(i+j)%3,hue) }
         else { _tower(x,z,n%5==1 ? 9.0 : 9.6,h,n%5==1 ? 2 : n%2,hue) }
         if visible { _close_mesh() }
      } }
   _open_mesh()
   ;; Bridges and beams over the streets, at alternating heights.
   ;; Their ends stand inside the towers, whatever the shape there.
   for i in range(4) { for j in range(4) {
         def bool near=_pair(i,j),far=_pair(i+1,j)
         def f64 x=154.0+36.0*float(i),z= -52.0+36.0*float(j)+_toward_pair(near,far),y=9.0+float((i*5+j*3)%4)*4.0
         if (i==1 || i==2) && j==2 || (near && far) { continue }
         if (i+j)%2==0 {
            _block(x,y,z,12.2,0.22,1.5,STEEL(),WALL)
            for s in [-1.0,1.0] { _block(x,y+0.85,z+1.42*float(s),12.0,0.07,0.07,AMBER(),WALL) _block(x,y+0.42,z+1.42*float(s),12.0,0.04,0.04,DARK()) }
         } else { _block(x,y+6.0,z,12.0,0.28,0.28,AMBER(),WALL) }
      } }
   for i in range(5) { for j in range(3) {
         def bool near=_pair(i,j),far=_pair(i,j+1)
         if i==2 && j>0 || (near && far) { continue }
         if (i+2*j)%3!=1 { _block(136.0+36.0*float(i)+_toward_pair(near,far),14.0+float((i*3+j*5)%4)*3.6,-34.0+36.0*float(j),0.28,0.28,12.0,CORAL(),WALL) }
      } }
   if visible { _close_mesh() }
}

fn prepare(bool visible=true) {
   "Build the road once: its collision tree and, when `visible`, its meshes."
   if _tk_tree { return }
   _tk_visible=visible
   _build_line()
   _tk_tree=tri.create(190000)
   if visible && !_tk_slab { _tk_slab=render_utils.pack_material_slab({"base_color_u32":0xffffffff,"material_u32":0x0000d000,"tex_id":-1}) }
   _open_mesh()
   for i in range(_tk_n) {
      _sweep(i)
      if i%90==89 && visible { _close_mesh() _open_mesh() }
   }
   if visible { _close_mesh() }
   _open_mesh() _pillars() if visible { _close_mesh() }
   _open_mesh() _grounds() _gate() if visible { _close_mesh() }
   _open_mesh() _drift_pad() if visible { _close_mesh() }
   _open_mesh() _ramps() if visible { _close_mesh() }
   _open_mesh() _yard() if visible { _close_mesh() }
   _open_mesh() _upright() if visible { _close_mesh() }
   _open_mesh() _sky(visible) if visible { _close_mesh() }
   _city(visible) _proving(visible)
   _=tri.build(_tk_tree,false)
   if _tk_verts { free(_tk_verts) }
   _tk_verts=0 _tk_cap=0 _tk_used=0
}

fn release() {
   for c in _tk_chunks { c[0]["material_slab"]=0 _=gfx.mesh_destroy(c[0]) }
   _tk_chunks=[]
   if _tk_slab { free(_tk_slab) _tk_slab=0 }
   if _tk_tree { tri.destroy(_tk_tree) _tk_tree=0 }
   if _tk_line { free(_tk_line) _tk_line=0 }
   _tk_n=0 _tk_near=0 _tk_start= -1.0 _layout=0
}

fn toward(list world,list eye,f64 near) list {
   "The world shrunk about the eye by a share `near`: nothing moves on screen, only its depth."
   mut m=matrix.mat4_identity()
   m[2]=1.0-near m[7]=1.0-near m[12]=1.0-near
   m[14]=near*float(eye[0]) m[15]=near*float(eye[1]) m[16]=near*float(eye[2])
   matrix.mat4_mul(world,m)
}

fn draw(list world,list eye) {
   if _tk_chunks.len==0 { return }
   gfx.set_unlit(false)
   for near in [0.0,0.0005,0.0011] {
      gfx.set_model_matrix(float(near)>0.0 ? toward(world,eye,float(near)) : world)
      for c in _tk_chunks {
         if float(c[7])==float(near) && gfx.world_box_visible(float(c[1]),float(c[2]),float(c[3]),float(c[4]),float(c[5]),float(c[6])) { _=gfx.draw_mesh(c[0]) }
      }
   }
   gfx.set_model_matrix(world)
   gfx.set_unlit(true)
}

fn cast_track(list world,f64 x,f64 z) {
   "The road's shadow, near the eye only."
   gfx.set_unlit(false)
   gfx.set_model_matrix(world)
   for c in _tk_chunks {
      if float(c[7])==0.0 && float(c[5])>0.4 && abs(float(c[1])-x)<float(c[4])+90.0 && abs(float(c[3])-z)<float(c[6])+90.0 &&
      gfx.world_box_visible(float(c[1]),float(c[2]),float(c[3]),float(c[4]),float(c[5]),float(c[6]),true) { _=gfx.draw_mesh(c[0]) }
   }
}

;; ---- Questions a driver asks ---------------------------------------------------------------------
fn length() f64 { _tk_len }

fn _nearest(f64 x,f64 y,f64 z) int {
   if _tk_n==0 { return -1 }
   mut int best= -1
   mut f64 least=1e18
   ;; Mostly the road just ahead of the last answer.
   mut int k= -24
   while k<=24 {
      def int i=(_tk_near+k+_tk_n)%_tk_n,o=ROW*i
      def f64 dx=read_f(_tk_line,o)-x,dy=read_f(_tk_line,o+1)-y,dz=read_f(_tk_line,o+2)-z,d=dx*dx+dy*dy+dz*dz
      if d<least { least=d best=i }
      k+=1
   }
   if least>150.0 {
      mut int i=0
      while i<_tk_n {
         def int o=ROW*i
         def f64 dx=read_f(_tk_line,o)-x,dy=read_f(_tk_line,o+1)-y,dz=read_f(_tk_line,o+2)-z,d=dx*dx+dy*dy+dz*dz
         if d<least { least=d best=i }
         i+=1
      }
   }
   _tk_near=best
   best
}

fn along(f64 x,f64 y,f64 z) f64 {
   "Share of the lap at a place, 0 at the start line, or -1 off the circuit."
   def int i=_nearest(x,y,z)
   if i<0 { return -1.0 }
   def f64 dx=_num(i,0)-x,dy=_num(i,1)-y,dz=_num(i,2)-z
   if dx*dx+dy*dy+dz*dz>90.0 { return -1.0 }
   ;; The line starts in the first corner, the lap at the gate.
   mut f64 s=(_num(i,10)-_start())/_tk_len
   if s<0.0 { s+=1.0 }
   s
}

fn _start() f64 {
   if _tk_start<0.0 {
      for i in range(_tk_n) { if _tk_start<0.0 && _num(i,2)> -113.0 && _num(i,2)< -111.0 && _num(i,0)>=0.0 && _num(i,3)>0.9 { _tk_start=_num(i,10) } }
      if _tk_start<0.0 { _tk_start=0.0 }
   }
   _tk_start
}

fn target(ptr out,f64 share,f64 metres) int {
   "Write the next centreline position and tangent to six doubles."
   if !out || _tk_n==0 || _tk_len<=0.0 || share<0.0 || share>=1.0 || metres<0.0 { return -1 }
   mut f64 s=share*_tk_len+_start()+metres
   s-=float(int(s/_tk_len))*_tk_len
   mut int lo=0,hi=_tk_n
   while hi-lo>1 {
      def int mid=(hi+lo)/2
      if _num(mid,10)<=s { lo=mid } else { hi=mid }
   }
   memcpy(out,_tk_line+8*ROW*lo,48)
   int(_num(lo,11))
}

fn sample(f64 share) list {
   "A place on the circuit: [position, forward, up]."
   mut f64 s=share*_tk_len+_start()
   if s>=_tk_len { s-=_tk_len }
   mut int i=0
   while i<_tk_n-1 && _num(i+1,10)<=s { i+=1 }
   return [_row(i,0),_row(i,3),_row(i,6)]
}

fn guide(ptr out,f64 x,f64 y,f64 z) int {
   "Within reach of the road: its kind there (0 road, 1 loop), with forward, right, up and the offset to the right in `out` (10 slots). -1 elsewhere."
   def int i=_nearest(x,y,z)
   if i<0 { return -1 }
   def int o=ROW*i
   def f64 fx=read_f(_tk_line,o+3),fy=read_f(_tk_line,o+4),fz=read_f(_tk_line,o+5),ux=read_f(_tk_line,o+6),uy=read_f(_tk_line,o+7),uz=read_f(_tk_line,o+8)
   def f64 rx=fy*uz-fz*uy,ry=fz*ux-fx*uz,rz=fx*uy-fy*ux
   def f64 dx=x-read_f(_tk_line,o),dy=y-read_f(_tk_line,o+1),dz=z-read_f(_tk_line,o+2)
   def f64 side=dx*rx+dy*ry+dz*rz,up=dx*ux+dy*uy+dz*uz
   if abs(side)>read_f(_tk_line,o+9)+2.0 || up< -1.0 || up>3.0 { return -1 }
   write_f(out,0,fx) write_f(out,1,fy) write_f(out,2,fz) write_f(out,3,rx) write_f(out,4,ry) write_f(out,5,rz)
   write_f(out,6,ux) write_f(out,7,uy) write_f(out,8,uz) write_f(out,9,side)
   int(read_f(_tk_line,o+11))==1 ? 1 : 0
}
