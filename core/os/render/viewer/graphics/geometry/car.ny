;; The Lab uses an open tube chassis and the live player armature.
;; The optional historic coupe body remains available to mesh callers.
;; Keywords: car rally coupe mesh generator panels wheel interior
;; A stylized rally coupe built from numbers alone: no model file, no
;; texture, no livery. The proportions (short wheelbase, box flares, deep
;; wedge nose, tall wing) were studied on James Rooney Barker's "Low Poly,
;; Stylized Audi Sport Quattro S1 E2" (CC-BY-NC-4.0); every panel here is
;; laid out by the tables and profiles below.
;;
;;   def parts=car.build()     ; [{"group","finish","n","tris","pos","nor","idx","col"}]
;;
;; Axes as in core/math/physics/vehicle.ny: x left, y up, z forward, origin
;; at the centre of mass, HEIGHT above the road. Inside this file y is
;; measured from the road and shifted on the way out. A group is a piece that
;; can move, dent or fall off on its own; one group has one mesh per finish.
;; Wheels, steering wheel, lever and pedals are built about their own pivot.
module core.os.render.viewer.graphics.geometry.car(build,release,hold,resume,adopt,SHELLS,WHEELS,cage,PIPES,hinge,imported,normals,screen,BODY_INK,PAINT,TRIM,METAL,RUBBER,CLOTH,GLASS,LAMP,ALLOY,
   WHEEL_PIVOT,STEER_PIVOT,STEER_TILT,STEER_R,LEVER_PIVOT,PEDAL_PIVOT,PEDAL_X,SEAT,DOOR_HINGE,BONNET_HINGE,GAUGES,SEAT_EYE,LAMPS,spots)
use core
use core.math (sin,cos,sqrt,abs,exp,log)
use core.common as cmn
use core.os (path_resolve_repo_asset)
use core.math.parse.3d.gltf.compose as compose
use core.tbuf (f64buf_new)
use core.math.physics.bvh (read_f,write_f,low,high)

;; The authored origin of the mesh is fixed independently of the mass frame.
def f64 HEIGHT=0.44
def int PAINT=0
def int TRIM=1
def int METAL=2
def int RUBBER=3
def int CLOTH=4
def int GLASS=5
def int LAMP=6
def int ALLOY=7

;; Pivots, on the car (origin at the centre of mass). The driver sits left.
fn WHEEL_PIVOT(int i) list { i==0 ? [0.80,-0.11,1.14] : (i==1 ? [-0.80,-0.11,1.14] : (i==2 ? [0.82,-0.11,-1.22] : [-0.82,-0.11,-1.22])) }
def f64 STEER_R=0.175
def f64 STEER_TILT=0.42

fn STEER_PIVOT() list { return [0.36,0.355,0.175] }

fn LEVER_PIVOT() list { return [0.05,0.0,0.10] }

fn PEDAL_PIVOT() list { return [0.36,0.075,0.605] }

fn PEDAL_X(int i) f64 { "Throttle, brake, clutch." i==0 ? 0.245 : (i==1 ? 0.355 : 0.465) }

;; The hip point sits above the compressed cushion. Controls and camera
;; use the same reference even when another car was baked for the garage.
fn SEAT() list { return [0.36,0.429-HEIGHT,-0.286] }

fn SEAT_EYE() list {
   def hip=SEAT()
   [hip[0],float(hip[1])+0.658,float(hip[2])-0.043]
}

fn DOOR_HINGE() list { return [0.69,0.10,0.64] }

;; Bodywork over one cabin. Presets name a shell; the garage swaps them.
fn SHELLS() list { return ["open","coupe","sports","hatch","expedition","crawler","sprint","raid","moto"] }

;; Wheel sets: the name on offer, the word a preset uses, and the meshes.
fn WHEELS() list {
   return [["Beadlock","beadlock","rim","tyre"],["Five spoke","five","rim_road","tyre_road"],["Ten spoke","ten","rim_ten","tyre_road"],
      ["Mesh","mesh","rim_mesh","tyre_road"],["Turbine","turbine","rim_turbine","tyre_road"],["Rally six","rally","rim_rally","tyre_rally"],
      ["Steel","steel","rim_steel","tyre_rally"]]
}

fn cage(int shell) bool { "Tube chassis with forward-hinged half doors." shell==0 || shell>=4 }

fn PIPES(int shell) list {
   "Exhaust outlets of the built body, in the same frame as the lamps."
   if shell==8 { return [[0.17,0.315,-0.87]] }
   if cage(shell) { return [[0.352,-0.11,-2.04],[-0.352,-0.11,-2.04]] }
   if !_model {
      def p=[-0.50,-0.14,-2.09]
      if shell>1 { _reshape_point(p,0,shell==2) }
      return [p]
   }
   if shell==1 { return [[-0.415,-0.169,-2.234],[0.415,-0.169,-2.234]] }
   if shell==2 { return [[-0.414,-0.178,-2.0],[-0.489,-0.178,-2.0]] }
   return [[0.42,-0.183,-1.925]]
}

fn hinge(int shell) list {
   if cage(shell) { return DOOR_HINGE() }
   shell==1 ? [0.80,0.10,0.645] : (shell==2 ? [0.86,0.10,0.592] : [0.84,0.10,0.77])
}

fn BONNET_HINGE() list { return [0.0,0.50,0.87] }

fn GAUGES() list { "Dial centres and radius." return [[0.36,0.445,0.560,0.050],[0.245,0.440,0.555,0.036],[0.475,0.440,0.555,0.036]] }

;; Lamp centres: two headlights, the brake lights, for beams and glow.
fn LAMPS() list { return [[0.54,0.225,1.93],[-0.54,0.225,1.93],[0.66,0.36,-1.99],[-0.66,0.36,-1.99]] }

;; ---- Triangles as they are laid down ------------------------------------------
def int CAP=190000
def int REC=11
mut ptr _soup=0
mut int _count=0
mut list _parts=[]
mut int _part=0
mut int _twin=0
mut int _ink=0
mut bool _both=false
mut f64 _cell=0.10
mut f64 _drop=0.0
mut int _shell=1
mut bool _model=false
mut dict _panes={}

fn imported() bool { "Whether the last body came from a local model file." _model }

fn _rgb(f64 r,f64 g,f64 b) int {
   def int x=int(low(255.0,r*255.0)),y=int(low(255.0,g*255.0)),z=int(low(255.0,b*255.0))
   x|(y<<8)|(z<<16)|(255<<24)
}

fn _slot(str group,int finish) int {
   mut int i=0
   while i<_parts.len {
      if _parts[i][0]==group && int(_parts[i][1])==finish { return i }
      i+=1
   }
   _parts=_parts.append([group,finish])
   i
}

fn _into(str group,int finish,f64 r,f64 g,f64 b,bool both=false) {
   ;; Send what follows to a group. `both` lays a mirrored copy as well: in
   ;; the "_r" twin of an "_l" group, else in the same one.
   _ink=_rgb(r,g,b)
   _part=_slot(group,finish)
   _both=both
   _twin=_part
   def int n=group.len
   if both && n>2 && group[n-2:]=="_l" { _twin=_slot(group[:n-2]+"_r",finish) }
}

fn _put(f64 ax,f64 ay,f64 az,f64 bx,f64 by,f64 bz,f64 cx,f64 cy,f64 cz,int part) {
   if _count>=CAP { return }
   def f64 ux=bx-ax,uy=by-ay,uz=bz-az,vx=cx-ax,vy=cy-ay,vz=cz-az
   def f64 x=uy*vz-uz*vy,y=uz*vx-ux*vz,z=ux*vy-uy*vx
   if x*x+y*y+z*z<1e-16 { return }
   def int o=_count*REC
   write_f(_soup,o,ax) write_f(_soup,o+1,ay-_drop) write_f(_soup,o+2,az)
   write_f(_soup,o+3,bx) write_f(_soup,o+4,by-_drop) write_f(_soup,o+5,bz)
   write_f(_soup,o+6,cx) write_f(_soup,o+7,cy-_drop) write_f(_soup,o+8,cz)
   write_f(_soup,o+9,float(part)) write_f(_soup,o+10,float(_ink))
   _count+=1
}

fn _tri(f64 ax,f64 ay,f64 az,f64 bx,f64 by,f64 bz,f64 cx,f64 cy,f64 cz) {
   _put(ax,ay,az,bx,by,bz,cx,cy,cz,_part)
   if _both { _put(-ax,ay,az,-cx,cy,cz,-bx,by,bz,_twin) }
}

fn _gap(list a,list b) f64 {
   def f64 x=float(a[0])-float(b[0]),y=float(a[1])-float(b[1]),z=float(a[2])-float(b[2])
   sqrt(x*x+y*y+z*z)
}

;; Four corners, counter-clockwise seen from outside, cut into cells so a
;; dent has vertices to move.
fn _quad(list a,list b,list c,list d) {
   def int nu=int(high(1.0,high(_gap(a,b),_gap(d,c))/_cell+0.75)),nv=int(high(1.0,high(_gap(b,c),_gap(a,d))/_cell+0.75))
   def f64 ax=float(a[0]),ay=float(a[1]),az=float(a[2]),bx=float(b[0]),by=float(b[1]),bz=float(b[2])
   def f64 cx=float(c[0]),cy=float(c[1]),cz=float(c[2]),dx=float(d[0]),dy=float(d[1]),dz=float(d[2])
   mut int i=0
   while i<nu {
      def f64 u0=float(i)/float(nu),u1=float(i+1)/float(nu)
      mut int j=0
      while j<nv {
         def f64 v0=float(j)/float(nv),v1=float(j+1)/float(nv)
         def f64 a0=(1.0-u0)*(1.0-v0),b0=u0*(1.0-v0),c0=u0*v0,d0=(1.0-u0)*v0
         def f64 a1=(1.0-u1)*(1.0-v0),b1=u1*(1.0-v0),c1=u1*v0,d1=(1.0-u1)*v0
         def f64 a2=(1.0-u1)*(1.0-v1),b2=u1*(1.0-v1),c2=u1*v1,d2=(1.0-u1)*v1
         def f64 a3=(1.0-u0)*(1.0-v1),b3=u0*(1.0-v1),c3=u0*v1,d3=(1.0-u0)*v1
         def f64 px=ax*a0+bx*b0+cx*c0+dx*d0,py=ay*a0+by*b0+cy*c0+dy*d0,pz=az*a0+bz*b0+cz*c0+dz*d0
         def f64 qx=ax*a1+bx*b1+cx*c1+dx*d1,qy=ay*a1+by*b1+cy*c1+dy*d1,qz=az*a1+bz*b1+cz*c1+dz*d1
         def f64 rx=ax*a2+bx*b2+cx*c2+dx*d2,ry=ay*a2+by*b2+cy*c2+dy*d2,rz=az*a2+bz*b2+cz*c2+dz*d2
         def f64 sx=ax*a3+bx*b3+cx*c3+dx*d3,sy=ay*a3+by*b3+cy*c3+dy*d3,sz=az*a3+bz*b3+cz*c3+dz*d3
         _tri(px,py,pz,qx,qy,qz,rx,ry,rz)
         _tri(px,py,pz,rx,ry,rz,sx,sy,sz)
         j+=1
      }
      i+=1
   }
}

;; Skin between polylines of equal length. Row by row, the outside is on the
;; left of (along the rows) x (along the points); `turn` swaps it.
fn _skin(list rows,bool turn=false) {
   for i in range(rows.len-1) {
      def a=rows[i],b=rows[i+1]
      for k in range(a.len-1) {
         if turn { _quad(a[k],a[k+1],b[k+1],b[k]) } else { _quad(a[k],b[k],b[k+1],a[k+1]) }
      }
   }
}

;; A closed body from rings of equal length, each ending on its first point.
;; Which way is out follows from the volume it encloses, so callers need not
;; think about winding. Rings may shrink to a point at either end.
fn _closed(list rows) {
   mut f64 vol=0.0
   for i in range(rows.len-1) {
      def list a=rows[i]
      def list b=rows[i+1]
      for k in range(a.len-1) {
         def list p=a[k]
         def list q=b[k]
         def list r=b[k+1]
         def list t=a[k+1]
         vol+=_dot3(p,_cross(q,r))+_dot3(p,_cross(r,t))
      }
   }
   _skin(rows,vol<0.0)
}

fn _dot3(list a,list b) f64 { float(a[0])*float(b[0])+float(a[1])*float(b[1])+float(a[2])*float(b[2]) }

;; Position on a rounded square of radius one: power 2 is a circle, more is boxier.
fn _round(f64 a,f64 power) list {
   def f64 c=cos(a),s=sin(a)
   def f64 k=1.0/_pow(_pow(abs(c),power)+_pow(abs(s),power),1.0/power)
   return [c*k,s*k]
}

fn _pow(f64 x,f64 e) f64 { x<=1e-9 ? 0.0 : exp(e*log(x)) }

;; A smooth pod about `p` with half sizes along r, u and f, cut flat at the
;; share `back` of its length (1 leaves it whole). Mirrors, rests, knobs.
fn _pod(list p,list r,list u,list f,f64 back=1.0,int sides=20) {
   mut list rows=[]
   for i in range(11) {
      def f64 t= -back+(1.0+back)*float(i)/10.0
      def f64 wide=(i==0 && back>0.99) || i==10 ? 0.0 : _pow(1.0-_pow(abs(t),2.6),1.0/2.6)
      if i==0 && back<0.99 { mut list lid=[] for k in range(sides+1) { lid=lid.append(_mix3(p,r,0.0,u,0.0,f,t)) } rows=rows.append(lid) }
      mut list row=[]
      for k in range(sides+1) {
         def list q=_round(6.283185307179586*float(k%sides)/float(sides),2.9)
         row=row.append(_mix3(p,r,wide*float(q[0]),u,wide*float(q[1]),f,t))
      }
      rows=rows.append(row)
   }
   _closed(rows)
}

;; Door mirrors at the front corner of the side window, and the glass in them.
fn _mirrors(f64 x,f64 y,f64 z) {
   def f64 keep=_cell
   _cell=1.0
   _body("mirror_l")
   _pod([x+0.115,y+0.020,z+0.012],[0.098,0.0,-0.010],[0.0,0.060,0.0],[0.007,0.0,0.058],0.42)
   _dark("mirror_l")
   _pod([x+0.030,y-0.022,z+0.012],[0.062,0.012,0.0],[0.0,0.016,0.0],[0.0,0.0,0.030],1.0,14)
   ;; A dark rim stands out of the back of the housing and holds the glass,
   ;; which is turned a little toward the driver.
   mut list deep=[],lip=[],inner=[],pane=[],back=[]
   for k in range(33) {
      def list q=_round(6.283185307179586*float(k%32)/32.0,2.9)
      def f64 a=float(q[0]),b=float(q[1]),lean= -0.012*a
      deep=deep.append([x+0.115+0.093*a,y+0.020+0.0555*b,z-0.006])
      lip=lip.append([x+0.115+0.091*a,y+0.020+0.0535*b,z-0.056+lean])
      inner=inner.append([x+0.115+0.085*a,y+0.020+0.0480*b,z-0.056+lean])
      pane=pane.append([x+0.115+0.085*a,y+0.020+0.0480*b,z-0.053+lean])
      back=back.append([x+0.115,y+0.020,z-0.0545])
   }
   _into("mirror_l",TRIM,0.045,0.048,0.055,true)
   _skin([deep,lip]) _skin([lip,inner]) _skin([inner,pane])
   _into("mirror_l",METAL,0.80,0.85,0.89,true)
   _skin([back,pane],true)
   _cell=keep
}

;; A box with cut edges along three axes given as vectors of half size.
fn _block(list p,list r,list u,list f,f64 cut) {
   def f64 lr=_gap(r,[0.0,0.0,0.0]),lu=_gap(u,[0.0,0.0,0.0]),lf=_gap(f,[0.0,0.0,0.0])
   def f64 c=low(cut,0.8*low(lr,low(lu,lf)))
   def f64 ir=1.0-c/lr,iu=1.0-c/lu,jf=1.0-c/lf
   def dirs=[[r,u,f,ir,iu,jf],[u,f,r,iu,jf,ir],[f,r,u,jf,ir,iu]]
   for d in dirs {
      def a=d[0],b=d[1],e=d[2]
      def f64 ia=float(d[3]),ib=float(d[4]),ie=float(d[5])
      for s in [1.0,-1.0] {
         def f64 q=float(s)
         _quad(_mix3(p,a,q,b,-ib*q,e,-ie),_mix3(p,a,q,b,ib*q,e,-ie),_mix3(p,a,q,b,ib*q,e,ie),_mix3(p,a,q,b,-ib*q,e,ie))
         ;; The two bevels along e that start from this face.
         for t in [1.0] {
            _quad(_mix3(p,a,q,b,ib*q,e,-ie),_mix3(p,a,ia*q,b,q,e,-ie),_mix3(p,a,ia*q,b,q,e,ie),_mix3(p,a,q,b,ib*q,e,ie))
            _quad(_mix3(p,a,q,b,-ib*q,e,ie),_mix3(p,a,ia*q,b,-q,e,ie),_mix3(p,a,ia*q,b,-q,e,-ie),_mix3(p,a,q,b,-ib*q,e,-ie))
         }
      }
   }
   ;; Corners.
   for x in [1.0,-1.0] { for y in [1.0,-1.0] { for z in [1.0,-1.0] {
            def a=_mix3(p,r,float(x),u,float(y)*iu,f,float(z)*jf),b=_mix3(p,r,float(x)*ir,u,float(y),f,float(z)*jf),c3=_mix3(p,r,float(x)*ir,u,float(y)*iu,f,float(z))
            if float(x)*float(y)*float(z)>0.0 { _flat3(a,b,c3) } else { _flat3(a,c3,b) }
         } } }
}

fn _flat3(list a,list b,list c) {
   _tri(float(a[0]),float(a[1]),float(a[2]),float(b[0]),float(b[1]),float(b[2]),float(c[0]),float(c[1]),float(c[2]))
}

fn _mix3(list p,list a,f64 x,list b,f64 y,list c,f64 z) list {
   return [float(p[0])+float(a[0])*x+float(b[0])*y+float(c[0])*z,float(p[1])+float(a[1])*x+float(b[1])*y+float(c[1])*z,float(p[2])+float(a[2])*x+float(b[2])*y+float(c[2])*z]
}

fn _box(f64 x,f64 y,f64 z,f64 w,f64 h,f64 d,f64 cut=0.006) {
   _block([x,y,z],[w*0.5,0.0,0.0],[0.0,h*0.5,0.0],[0.0,0.0,d*0.5],cut)
}

;; A box leaning about x by `a` radians (positive tips the top forward).
fn _tilted(f64 x,f64 y,f64 z,f64 w,f64 h,f64 d,f64 a,f64 cut=0.006) {
   def f64 c=cos(a),s=sin(a)
   _block([x,y,z],[w*0.5,0.0,0.0],[0.0,c*h*0.5,s*h*0.5],[0.0,-s*d*0.5,c*d*0.5],cut)
}

fn _unit(list a) list {
   def f64 n=1.0/high(1e-9,_gap(a,[0.0,0.0,0.0]))
   return [float(a[0])*n,float(a[1])*n,float(a[2])*n]
}

fn _cross(list a,list b) list {
   def f64 ax=float(a[0]),ay=float(a[1]),az=float(a[2]),bx=float(b[0]),by=float(b[1]),bz=float(b[2])
   return [ay*bz-az*by,az*bx-ax*bz,ax*by-ay*bx]
}

;; A surface of revolution about `axis` from `p`: profile [[along, radius],..].
;; Walking the profile with the axis pointing away, the outside is on the left.
fn _lathe(list p,list axis,list profile,int sides) {
   def list w=_unit(axis)
   def list u=_unit(_cross(abs(float(w[1]))<0.9 ? [0.0,1.0,0.0] : [1.0,0.0,0.0],w)),v=_cross(w,u)
   mut list rows=[]
   for i in range(sides+1) {
      def f64 t=6.283185307179586*float(i%sides)/float(sides),c=cos(t),s=sin(t)
      mut list row=[]
      for q in profile { row=row.append(_mix3(p,w,float(q[0]),u,c*float(q[1]),v,s*float(q[1]))) }
      rows=rows.append(row)
   }
   _skin(rows)
}

fn _tube(list a,list b,f64 r,int sides=8) {
   def d=[float(b[0])-float(a[0]),float(b[1])-float(a[1]),float(b[2])-float(a[2])]
   def f64 n=_gap(a,b)
   def f64 keep=_cell
   _cell=9.0
   _lathe(a,d,[[0.0,0.0],[0.0,r],[n,r],[n,0.0]],sides)
   _cell=keep
}

fn _pipe(list pts,f64 r,int sides=8) {
   for i in range(pts.len-1) { _tube(pts[i],pts[i+1],r,sides) }
}

;; ---- The side of the body ------------------------------------------------------
;; One row per station, nose to tail: z, then x and y of five lines that run
;; the length of the car: sill, flank, waist, shoulder, belt. The flares are
;; the places where the first three swing out to 0.95.
fn _stations() list {
   return [
      [ 1.900, 0.835,0.20, 0.850,0.30, 0.845,0.640, 0.800,0.715, 0.745,0.775],
      [ 1.640, 0.925,0.20, 0.938,0.30, 0.933,0.712, 0.872,0.788, 0.755,0.825],
      [ 1.535, 0.945,0.20, 0.956,0.30, 0.952,0.735, 0.893,0.812, 0.758,0.842],
      [ 0.735, 0.945,0.20, 0.956,0.30, 0.952,0.760, 0.893,0.846, 0.776,0.950],
      [ 0.655, 0.788,0.20, 0.806,0.30, 0.826,0.748, 0.812,0.832, 0.780,0.958],
      [-0.436, 0.788,0.20, 0.806,0.30, 0.828,0.762, 0.814,0.842, 0.784,0.968],
      [-0.660, 0.788,0.20, 0.806,0.30, 0.828,0.766, 0.814,0.846, 0.784,0.972],
      [-0.745, 0.945,0.20, 0.956,0.30, 0.952,0.790, 0.900,0.872, 0.782,0.975],
      [-1.660, 0.945,0.20, 0.956,0.30, 0.950,0.785, 0.896,0.870, 0.772,0.985],
      [-1.960, 0.890,0.20, 0.902,0.30, 0.896,0.752, 0.850,0.838, 0.745,0.958]]
}

mut list _table=[]

fn _side(f64 z,int line) list {
   ;; A point of one of the five lines at z.
   mut int i=0
   while i<_table.len-2 && z<float(_table[i+1][0]) { i+=1 }
   def a=_table[i],b=_table[i+1]
   def f64 t=low(1.0,high(0.0,(float(a[0])-z)/(float(a[0])-float(b[0]))))
   def int k=1+2*line
   return [float(a[k])+(float(b[k])-float(a[k]))*t,float(a[k+1])+(float(b[k+1])-float(a[k+1]))*t,z]
}

fn _flank(f64 z,f64 y) list {
   ;; The point of the side at height y, below the shoulder.
   for l in range(4) {
      def a=_side(z,l),b=_side(z,l+1)
      if y<=float(b[1]) || l==3 {
         def f64 t=high(0.0,(y-float(a[1]))/(float(b[1])-float(a[1])))
         return [float(a[0])+(float(b[0])-float(a[0]))*t,y,z]
      }
   }
   _side(z,4)
}

fn _lip(f64 z) list {
   ;; Where the side turns into bonnet, window sill and deck.
   def p=_side(z,4)
   return [float(p[0])-0.028,float(p[1])+0.013,z]
}

fn _strip(list zs,list heights) {
   ;; Side skin between the given heights (numbers) and lines (negative: line -k).
   mut list rows=[]
   for z in zs {
      mut list row=[]
      for h in heights {
         def f64 v=float(h)
         row=row.append(v<=-9.0 ? _lip(float(z)) : (v<0.0 ? _side(float(z),int(0.5-v)) : _flank(float(z),v)))
      }
      rows=rows.append(row)
   }
   _skin(rows)
}

fn _return(list pts,list into,bool turn=false) {
   ;; The folded edge of a panel along a shut line, so gaps look deep.
   mut list inner=[]
   for p in pts { inner=inner.append([float(p[0])+float(into[0]),float(p[1])+float(into[1]),float(p[2])+float(into[2])]) }
   def f64 keep=_cell
   _cell=0.3
   _skin([pts,inner],turn)
   _cell=keep
}

;; Wheel opening: the band between the arc and the rectangle z0..z1 up to the
;; waist line, a rolled lip and the liner behind it.
fn _arch(f64 cz,f64 r,f64 z0,f64 z1) {
   def f64 cy=0.33
   mut list angles=[]
   def f64 top0=float(_side(z0,2)[1]),top1=float(_side(z1,2)[1])
   def f64 slope=(top1-top0)/(z1-z0)
   ;; Corners of the rectangle fall on spokes, so nothing is left open.
   def f64 k1=_angle(z1-cz,top1-cy),k0=_angle(z0-cz,top0-cy)
   for part in [[0.0,k1,5],[k1,k0,14],[k0,3.141592653589793,5]] {
      def int n=int(part[2])
      for i in range(n) { angles=angles.append(float(part[0])+(float(part[1])-float(part[0]))*float(i)/float(n)) }
   }
   angles=angles.append(3.141592653589793)
   mut list arc=[]
   mut list edge=[]
   arc=arc.append(_out(_flank(cz+r,0.20),0.010)) edge=edge.append(_flank(z1,0.20))
   for a in angles {
      def f64 c=cos(float(a)),s=sin(float(a))
      mut f64 t=9.0
      if c>1e-6 { t=(z1-cz)/c }
      if c< -1e-6 { t=(z0-cz)/c }
      def f64 up=s-slope*c
      if up>1e-6 { t=low(t,(top0+slope*(cz-z0)-cy)/up) }
      def f64 ez=cz+t*c,ey=cy+t*s
      arc=arc.append(_out(_flank(cz+r*c,cy+r*s),0.010))
      edge=edge.append(_flank(ez,low(ey,float(_side(ez,2)[1]))))
   }
   arc=arc.append(_out(_flank(cz-r,0.20),0.010)) edge=edge.append(_flank(z0,0.20))
   _skin([edge,arc])
   ;; The lip turns in, a dark liner goes on over the wheel.
   mut list a1=[]
   mut list a2=[]
   mut list a3=[]
   for p in arc {
      def f64 y=float(p[1])-cy,z=float(p[2])-cz
      def f64 n=sqrt(high(0.0,y)*high(0.0,y)+z*z)
      def f64 g=(n+0.004)/n
      a1=a1.append([float(p[0])-0.012,cy+(y>0.0 ? y*g : y),cz+z*g])
      a2=a2.append([float(p[0])-0.075,cy+(y>0.0 ? y*g : y),cz+z*g])
      a3=a3.append([0.50,cy+(y>0.0 ? y*g : y),cz+z*g])
   }
   def f64 keep=_cell
   _cell=0.4
   _skin([arc,a1,a2])
   def int ink=_ink,part=_part,twin=_twin
   _into("shell",TRIM,0.035,0.037,0.042,true)
   _skin([a2,a3])
   ;; The inner wall of the well.
   for i in range(a3.len-1) { def p=a3[i],q=a3[i+1] _tri(0.50,cy,cz,float(p[0]),float(p[1]),float(p[2]),float(q[0]),float(q[1]),float(q[2])) }
   _ink=ink _part=part _twin=twin
   _cell=keep
}

fn _angle(f64 z,f64 y) f64 {
   ;; Angle of (z,y) from +z, 0 to pi, found by bisection on cosine.
   def f64 c=z/sqrt(z*z+y*y)
   mut f64 a=0.0,b=3.141592653589793
   for i in range(40) { def f64 m=0.5*(a+b) if cos(m)>c { a=m } else { b=m } }
   0.5*(a+b)
}

fn _out(list p,f64 d) list { return [float(p[0])+d,p[1],p[2]] }

;; ---- Paint ------------------------------------------------------------------------
fn _factory() list {
   if _shell==8 { return [0.31,0.81,0.055] }
   if _shell==4 { return [0.36,0.53,0.486] }
   if _shell==5 { return [0.98,0.43,0.045] }
   if _shell==6 { return [0.036,0.32,0.88] }
   if _shell==7 { return [0.30,0.445,0.35] }
   if _shell==2 { return [0.94,0.60,0.03] }
   if _shell==3 { return [0.86,0.87,0.85] }
   return [0.80,0.115,0.045]
}

fn _body(str group,bool both=true) { def c=_factory() _into(group,PAINT,float(c[0]),float(c[1]),float(c[2]),both) }

fn BODY_INK() int { "The colour the paint shop replaces." def c=_factory() _rgb(float(c[0]),float(c[1]),float(c[2])) }

fn _dark(str group,bool both=true) { _into(group,TRIM,0.045,0.048,0.055,both) }

fn _bonnet_y(f64 x,f64 z) f64 {
   def f64 e=float(_lip(z)[1]),u=x/0.70
   mut f64 y=e+0.026*(1.0-u*u)
   ;; A raised middle that fades out toward the nose and the screen.
   def f64 side=high(0.0,low(1.0,(0.335-abs(x))/0.055)),run=low(1.0,high(0.0,(1.86-z)/0.35))*low(1.0,high(0.0,(z-0.86)/0.12))
   y+0.024*side*run
}

fn _front() {
   ;; Fenders.
   _body("fender_l")
   _arch(1.14,0.388,0.735,1.535)
   _strip([1.90,1.77,1.64,1.535],[0.56,-2.0])
   _strip([0.735,0.695,0.659],[0.20,0.30,0.52,-2.0])
   _strip([1.90,1.77,1.64,1.535,1.33,1.13,0.93,0.735,0.695,0.659],[-2.0,-3.0,-4.0,-9.0])
   mut list cut=[]
   for h in [0.20,0.30,0.52] { cut=cut.append(_flank(0.659,float(h))) }
   for l in range(2,5) { cut=cut.append(_side(0.659,l)) }
   _return(cut.append(_lip(0.659)),[-0.05,0.0,0.0])
   ;; Bonnet.
   _body("bonnet")
   mut list rows=[]
   for z in [1.905,1.86,1.74,1.62,1.50,1.38,1.26,1.14,1.02,0.93,0.865] {
      mut list row=[]
      def f64 zz=float(z)
      def f64 wide=float(_lip(zz)[0])-0.007
      for x in [0.0,0.20,0.385,0.485,0.65,0.83,1.0] {
         def f64 xx=float(x)*wide
         row=row.append([xx,_bonnet_y(xx,zz),zz+(zz>1.9 ? 0.030*(1.0-float(x)*float(x)) : 0.0)])
      }
      rows=rows.append(row)
   }
   _skin(rows,true)
   mut list lead=[]
   for p in rows[0] { lead=lead.append(p) }
   _return(lead,[0.0,-0.03,-0.012],true)
   mut list brim=[]
   for row in rows { brim=brim.append(row[6]) }
   _return(brim,[0.0,-0.03,0.0],true)
   ;; Vents: a dark well under tilted slats in a raised frame.
   for v in [[0.47,1.17,0.20,0.30,5],[0.155,1.56,0.20,0.17,3]] {
      def f64 vx=float(v[0]),vz=float(v[1]),w=float(v[2]),d=float(v[3])
      def f64 y=_bonnet_y(vx,vz),lean=(_bonnet_y(vx,vz-d*0.5)-_bonnet_y(vx,vz+d*0.5))/d
      _dark("bonnet")
      _tilted(vx,y+0.001,vz,w,0.008,d,lean)
      def int n=int(v[4])
      _into("bonnet",TRIM,0.10,0.105,0.115,true)
      for i in range(n) {
         def f64 z=vz-d*0.5+d*(float(i)+0.5)/float(n)
         _tilted(vx,_bonnet_y(vx,z)+0.012,z,w-0.012,0.006,d/float(n)*0.95,lean-0.42,0.002)
      }
      _body("bonnet")
      _tilted(vx-w*0.5,y+0.007,vz,0.014,0.018,d+0.014,lean,0.004)
      _tilted(vx+w*0.5,y+0.005,vz,0.014,0.018,d+0.014,lean,0.004)
      _tilted(vx,_bonnet_y(vx,vz+d*0.5)+0.007,vz+d*0.5,w+0.014,0.018,0.014,lean,0.004)
      _tilted(vx,_bonnet_y(vx,vz-d*0.5)+0.007,vz-d*0.5,w+0.014,0.018,0.014,lean,0.004)
   }
   ;; Under it: a tray that closes the gaps, and the engine for when it is gone.
   _dark("shell")
   _quad([0.0,0.70,0.862],[0.0,0.60,1.90],[0.70,0.60,1.90],[0.735,0.70,0.862])
   _quad([0.735,0.70,0.862],[0.70,0.60,1.90],[0.722,0.745,1.90],[0.748,0.925,0.862])
   _into("shell",METAL,0.42,0.43,0.45,false)
   _box(0.02,0.735,1.36,0.34,0.16,0.58,0.02)
   _into("shell",TRIM,0.62,0.09,0.035,false)
   _box(0.02,0.822,1.36,0.20,0.035,0.54,0.012)
   _into("shell",METAL,0.66,0.67,0.69,false)
   for i in range(5) { _tube([0.12,0.80,1.14+0.11*float(i)],[0.36,0.76,1.14+0.11*float(i)],0.020,8) }
   _tube([0.36,0.76,1.10],[0.36,0.76,1.66],0.036,10)
   _into("shell",TRIM,0.10,0.105,0.115,false)
   _pipe([[-0.18,0.76,1.18],[-0.42,0.75,1.20],[-0.48,0.75,1.70]],0.034,10)
   _box(-0.46,0.775,1.02,0.28,0.12,0.22,0.02)
   _into("bonnet",METAL,0.75,0.76,0.78,true)
   ;; Quick-release pins.
   _into("bonnet",METAL,0.75,0.76,0.78,true)
   for q in [[0.58,1.80],[0.60,0.96]] { _lathe([float(q[0]),_bonnet_y(float(q[0]),float(q[1]))-0.002,float(q[1])],[0.0,1.0,0.0],[[0.010,0.0],[0.010,0.014],[0.0,0.018]],10) }
   ;; Nose: the face the lamps sit in.
   _body("nose")
   def f64 nz=1.905
   mut list low_row=[]
   mut list top_row=[]
   for x in [0.0,0.18,0.36,0.54,0.692] {
      low_row=low_row.append([float(x),0.545,nz+0.02])
      top_row=top_row.append([float(x),_bonnet_y(float(x),1.90)-0.012,nz+0.026*(1.0-float(x)*float(x)/0.48)-0.004])
   }
   _skin([low_row,top_row],true)
   _quad([0.692,0.545,nz+0.02],[0.848,0.545,nz-0.004],[0.845,0.64,nz-0.004],[0.692,float(top_row[4][1]),nz-0.004])
   _quad([0.692,float(top_row[4][1]),nz-0.004],[0.845,0.64,nz-0.004],[0.80,0.715,nz-0.004],[0.717,0.785,nz-0.004])
   ;; Grille between the headlights.
   _dark("nose")
   _box(0.0,0.665,1.925,0.66,0.155,0.02)
   _into("nose",TRIM,0.13,0.135,0.145,false)
   for i in range(5) { _box(0.0,0.605+0.030*float(i),1.938,0.65,0.007,0.012,0.002) }
   for i in range(9) { _box(-0.30+0.075*float(i),0.665,1.934,0.006,0.148,0.010,0.002) }
   _dark("nose")
   _box(0.545,0.665,1.916,0.40,0.175,0.03)
   _into("lamp_head_l",LAMP,0.92,0.95,1.0,true)
   _box(0.455,0.665,1.934,0.17,0.135,0.028,0.012)
   _box(0.635,0.665,1.930,0.155,0.135,0.028,0.012)
   ;; Round lamps: a pair before the grille, two pairs in the bumper.
   _lamp("nose","lamp_head_l",0.165,0.672,1.945,0.082)
}

;; Where each lens sits and faces, for the glow about it when it is lit:
;; [group, x, y, z, nx, ny, nz, size], y from the centre of mass.
mut list _spots=[]

fn spots() list { "Lenses of the last body built, left side: [group, position, facing, size, holder]." _spots }

fn _spot(str lens,list p,list n,f64 r,str holder) { _spots=_spots.append([lens,p[0],float(p[1])-_drop,p[2],n[0],n[1],n[2],r,holder]) }

fn _lamp(str holder,str lens,f64 x,f64 y,f64 z,f64 r) { _beam_lamp(holder,lens,[x,y,z],[0.0,0.0,1.0],r) }

fn _beam_lamp(str holder,str lens,list p,list n,f64 r) {
   ;; A round headlamp: housing, turned bezel, reflector bowl, and in the
   ;; lens group a bright ring round a projector.
   def f64 keep=_cell
   _cell=1.0
   _spot(lens,p,n,r,holder)
   _dark(holder)
   _lathe(p,n,[[-0.045,0.0],[-0.045,r*0.60],[-0.010,r*0.99],[0.012,r*1.07],[0.020,r*1.05]],28)
   _into(holder,METAL,0.74,0.76,0.79,true)
   _lathe(p,n,[[0.020,r*1.05],[0.026,r*1.00],[0.020,r*0.93]],28)
   _into(lens,LAMP,0.86,0.90,0.96,true)
   _lathe(p,n,[[0.020,r*0.93],[0.020,r*0.80]],28)
   _into(holder,METAL,0.50,0.53,0.57,true)
   _lathe(p,n,[[0.020,r*0.80],[0.002,r*0.56]],28)
   _dark(holder)
   _lathe(p,n,[[0.002,r*0.56],[0.014,r*0.53],[0.015,r*0.47]],24)
   _into(lens,LAMP,0.95,0.97,1.0,true)
   _lathe(p,n,[[0.015,r*0.47],[0.023,r*0.39],[0.027,r*0.26],[0.029,r*0.12],[0.0295,0.0]],24)
   _cell=keep
}

fn _bulb(str holder,str lens,list p,list n,f64 r,f64 cr,f64 cg,f64 cb) {
   ;; A round tail lamp: bezel, coloured dome, a deeper heart.
   def f64 keep=_cell
   _cell=1.0
   _spot(lens,p,n,r,holder)
   _dark(holder)
   _lathe(p,n,[[-0.030,r*0.80],[0.004,r*1.10],[0.013,r*1.08],[0.012,r*0.96]],28)
   _into(lens,LAMP,cr,cg,cb,true)
   _lathe(p,n,[[0.012,r*0.96],[0.020,r*0.80],[0.022,r*0.56]],28)
   _into(lens,LAMP,cr*0.62,cg*0.5,cb*0.5,true)
   _lathe(p,n,[[0.022,r*0.56],[0.016,r*0.50],[0.024,r*0.30],[0.027,0.0]],24)
   _cell=keep
}

fn _pane_lamp(str holder,str lens,list p,list n,f64 w,f64 h,list ink,int ribs) {
   ;; A flat lens on a sloping panel, standing a little proud of a dark
   ;; frame, with fine ribs moulded across it.
   def list f=_unit(n)
   def list r=_unit(_cross([0.0,1.0,0.0],f)),u=_cross(f,r)
   def f64 keep=_cell
   _cell=1.0
   _spot(lens,p,f,0.5*high(w,h),holder)
   _dark(holder)
   _slabbed(p,r,u,f,w+0.014,h+0.014,0.016,0.004)
   _into(lens,LAMP,float(ink[0]),float(ink[1]),float(ink[2]),true)
   _slabbed(_mix3(p,f,0.007,u,0.0,r,0.0),r,u,f,w,h,0.014,0.004)
   _into(lens,LAMP,float(ink[0])*0.55,float(ink[1])*0.55,float(ink[2])*0.55,true)
   for i in range(ribs) {
      def f64 t=(float(i)+1.0)/float(ribs+1)-0.5
      if w>=h { _slabbed(_mix3(p,f,0.0143,u,h*t,r,0.0),r,u,f,w*0.95,0.0030,0.0015,0.0004) }
      else { _slabbed(_mix3(p,f,0.0143,u,0.0,r,w*t),r,u,f,0.0030,h*0.95,0.0015,0.0004) }
   }
   _cell=keep
}

fn _slabbed(list p,list r,list u,list f,f64 w,f64 h,f64 d,f64 cut) {
   _block(p,[float(r[0])*w*0.5,float(r[1])*w*0.5,float(r[2])*w*0.5],[float(u[0])*h*0.5,float(u[1])*h*0.5,float(u[2])*h*0.5],
      [float(f[0])*d*0.5,float(f[1])*d*0.5,float(f[2])*d*0.5],cut)
}

;; Stations of a bumper in plan: x, z, outward direction; then rows of
;; height and how far out.
fn _wrap(list plan,list profile,f64 way) {
   mut list rows=[]
   for s in plan {
      mut list row=[]
      for q in profile {
         def f64 d=float(q[1])*(float(q[1])>0.0 ? float(s[4]) : 1.0)
         row=row.append([float(s[0])+float(s[2])*d,float(q[0]),(float(s[1])+float(s[3])*d)*way])
      }
      rows=rows.append(row)
   }
   _skin(rows,way>0.0)
}

fn _bumpers() {
   def plan=[[0.0,2.085,0.0,1.0,1.0],[0.26,2.085,0.0,1.0,1.0],[0.52,2.070,0.08,1.0,1.0],[0.72,2.000,0.50,0.87,0.9],[0.875,1.850,0.80,0.60,0.6],[0.935,1.690,0.98,0.20,0.35],[0.956,1.545,1.0,0.0,0.15]]
   _body("bumper_f")
   _wrap(plan,[[0.556,-0.17],[0.556,-0.030],[0.535,-0.004],[0.42,0.018],[0.300,0.045],[0.262,0.075]],1.0)
   _dark("bumper_f")
   _wrap(plan,[[0.262,0.075],[0.218,0.145],[0.192,0.155],[0.178,0.140],[0.178,-0.30]],1.0)
   _return([_flank(1.545,0.178),_flank(1.545,0.30),_flank(1.545,0.556)],[-0.10,0.0,0.0],true)
   ;; Mouth, brake ducts and their frames.
   _tilted(0.0,0.385,2.108,0.52,0.165,0.022,-0.26)
   _box(0.75,0.335,2.022,0.12,0.09,0.02)
   _into("bumper_f",TRIM,0.14,0.145,0.155,false)
   for i in range(4) { _box(0.0,0.330+0.037*float(i),2.134-0.0099*float(i),0.51,0.007,0.012,0.002) }
   for i in range(6) { _tilted(-0.20+0.08*float(i),0.385,2.118,0.006,0.155,0.010,-0.26,0.002) }
   _body("bumper_f")
   _tilted(0.268,0.385,2.114,0.018,0.185,0.026,-0.26)
   _box(0.13,0.474,2.092,0.275,0.018,0.026) _box(0.13,0.296,2.138,0.275,0.018,0.026)
   ;; Dive fins on the corners.
   _dark("bumper_f")
   _quad([0.83,0.33,1.945],[0.985,0.30,1.80],[0.985,0.36,1.62],[0.92,0.40,1.70])
   _quad([0.92,0.39,1.70],[0.985,0.35,1.62],[0.985,0.29,1.80],[0.83,0.32,1.945])
   _lamp("bumper_f","lamp_fog_l",0.375,0.452,2.112,0.070)
   _lamp("bumper_f","lamp_fog_l",0.560,0.452,2.090,0.070)
   ;; Tow eye.
   _into("bumper_f",METAL,0.85,0.30,0.05,false)
   _box(-0.40,0.315,2.125,0.02,0.05,0.07,0.006)
   def back=[[0.0,2.055,0.0,1.0,1.0],[0.30,2.055,0.0,1.0,1.0],[0.62,2.040,0.10,1.0,1.0],[0.80,1.975,0.60,0.80,1.0],[0.90,1.850,0.92,0.40,0.5],[0.940,1.745,1.0,0.1,0.2],[0.953,1.652,1.0,0.0,0.1]]
   _body("bumper_r")
   _wrap(back,[[0.556,-0.12],[0.556,-0.022],[0.535,0.0],[0.42,0.008],[0.335,0.002],[0.300,-0.03]],-1.0)
   _dark("bumper_r")
   _wrap(back,[[0.300,-0.03],[0.215,-0.10],[0.205,-0.30]],-1.0)
   for x in [0.0,0.17,0.34] { _box(float(x),0.245,-1.985,0.012,0.10,0.24,0.004) }
   _return([_flank(-1.652,0.205),_flank(-1.652,0.30),_flank(-1.652,0.556)],[-0.10,0.0,0.0])
   ;; Exhaust, off to one side, and the plain plate space.
   def f64 keep=_cell
   _cell=1.0
   _into("bumper_r",METAL,0.62,0.60,0.57,false)
   _lathe([-0.50,0.300,-1.86],[0.0,0.0,-1.0],[[0.0,0.050],[0.215,0.050],[0.222,0.047],[0.222,0.041],[0.10,0.040]],18)
   _into("bumper_r",TRIM,0.015,0.015,0.017,false)
   _lathe([-0.50,0.300,-1.96],[0.0,0.0,-1.0],[[0.01,0.041],[0.01,0.0]],18)
   _lathe([-0.50,0.300,-1.98],[0.0,0.0,-1.0],[[0.052,0.0],[0.052,0.075],[0.078,0.072],[0.078,0.054]],18)
   _cell=keep
   _into("bumper_r",METAL,0.85,0.30,0.05,false)
   _box(0.44,0.355,-2.075,0.02,0.05,0.07,0.006)
}

fn _doors() {
   def zs=[0.651,0.55,0.44,0.33,0.22,0.11,0.0,-0.11,-0.22,-0.33,-0.432]
   _body("door_l")
   _strip(zs,[0.278,0.36,0.50,0.62,-2.0,-3.0,-4.0,-9.0])
   mut list fore=[]
   mut list aft=[]
   for h in [0.278,0.36,0.50,0.62] { fore=fore.append(_flank(0.651,float(h))) aft=aft.append(_flank(-0.432,float(h))) }
   for l in range(2,5) { fore=fore.append(_side(0.651,l)) aft=aft.append(_side(-0.432,l)) }
   fore=fore.append(_lip(0.651)) aft=aft.append(_lip(-0.432))
   _return(fore,[-0.06,0.0,0.0],true) _return(aft,[-0.06,0.0,0.0])
   mut list foot=[]
   for z in zs { foot=foot.append(_flank(float(z),0.278)) }
   _return(foot,[-0.06,0.0,0.0])
   ;; A pressed line along the door.
   _dark("door_l")
   mut list a=[]
   mut list b=[]
   for z in zs { def p=_flank(float(z),0.532),q=_flank(float(z),0.548) a=a.append(_out(p,0.0015)) b=b.append(_out(q,0.0015)) }
   _skin([b,a])
   ;; Trim card inside, with a pull and a pocket.
   _into("door_l",CLOTH,0.075,0.078,0.088,true)
   _quad([0.745,0.27,-0.43],[0.745,0.27,0.65],[0.735,0.965,0.65],[0.735,0.965,-0.43])
   _into("door_l",CLOTH,0.45,0.075,0.04,true)
   _box(0.732,0.62,0.05,0.020,0.045,0.46,0.008)
   _into("door_l",TRIM,0.05,0.052,0.058,true)
   _box(0.728,0.42,0.12,0.03,0.14,0.52,0.01)
   _dark("door_l")
   _box(0.835,0.800,-0.31,0.022,0.026,0.13,0.006)
   _mirrors(0.785,0.985,0.560)
}

fn _tail() {
   _body("shell")
   ;; Sill under the door.
   _strip([0.659,0.30,-0.06,-0.436],[0.20,0.272])
   _into("skirt_l",TRIM,0.045,0.048,0.055,true)
   mut list a=[]
   mut list b=[]
   mut list c=[]
   mut list d=[]
   for z in [0.70,0.35,0.0,-0.35,-0.70] {
      def f64 zz=float(z)
      a=a.append([0.795,0.258,zz]) b=b.append([0.862,0.240,zz]) c=c.append([0.868,0.176,zz]) d=d.append([0.76,0.170,zz])
   }
   _skin([a,b,c,d])
   ;; Rear quarter.
   _body("shell")
   _arch(-1.22,0.393,-1.66,-0.80)
   _strip([-0.440,-0.55,-0.660,-0.70,-0.745,-0.80],[0.20,0.30,0.52,-2.0])
   _strip([-1.66,-1.76,-1.86,-1.96],[0.56,-2.0])
   _strip([-0.440,-0.55,-0.660,-0.70,-0.745,-0.90,-1.06,-1.22,-1.38,-1.54,-1.66,-1.76,-1.86,-1.96],[-2.0,-3.0,-4.0,-9.0])
   mut list cut=[]
   for h in [0.20,0.30,0.52] { cut=cut.append(_flank(-0.440,float(h))) }
   for l in range(2,5) { cut=cut.append(_side(-0.440,l)) }
   _return(cut.append(_lip(-0.440)),[-0.05,0.0,0.0],true)
   ;; The step in front of the rear wheel feeds the intercoolers.
   def lo0=_flank(-0.668,0.35),lo1=_flank(-0.738,0.35),hi0=_flank(-0.668,0.70),hi1=_flank(-0.738,0.70)
   _dark("shell")
   _quad(_shove(lo0),_shove(lo1),_shove(hi1),_shove(hi0))
   _body("shell")
   for i in range(4) {
      def f64 y=0.42+0.07*float(i)
      def p=_flank(-0.668,y),q=_flank(-0.738,y)
      _tube([float(p[0])+0.004,y,-0.664],[float(q[0])+0.004,y,-0.734],0.007,6)
   }
   ;; Slots that let the wheel wells breathe.
   _dark("shell")
   for i in range(4) {
      def f64 z=-1.715-0.055*float(i)
      def f64 x=float(_flank(z,0.68)[0])
      _block([x-0.004,0.665,z],[0.008,0.0,0.0],[0.0,0.065,0.012],[0.0,0.0,0.013],0.003)
   }
   ;; Tail panel.
   _body("shell")
   def f64 tz= -1.962
   mut list lowr=[]
   mut list topr=[]
   for x in [0.717,0.52,0.26,0.0] { lowr=lowr.append([float(x),0.545,tz-0.01]) topr=topr.append([float(x),_deck_y(float(x),-1.96),tz]) }
   _skin([lowr,topr],true)
   _quad([0.900,0.545,tz+0.004],[0.717,0.545,tz-0.01],[0.717,float(topr[0][1]),tz],[0.896,0.752,tz+0.002])
   _quad([0.896,0.752,tz+0.002],[0.717,float(topr[0][1]),tz],[0.745,0.958,tz+0.002],[0.850,0.838,tz+0.002])
   ;; Two radiators behind mesh, framed.
   _dark("shell")
   _box(0.285,0.725,-1.968,0.43,0.24,0.016)
   _into("shell",TRIM,0.15,0.155,0.165,true)
   for i in range(7) { _box(0.285,0.630+0.032*float(i),-1.978,0.42,0.006,0.010,0.002) }
   for i in range(7) { _box(0.105+0.06*float(i),0.725,-1.975,0.006,0.23,0.008,0.002) }
   _body("shell")
   _box(0.285,0.852,-1.976,0.47,0.018,0.026) _box(0.285,0.598,-1.976,0.47,0.018,0.026)
   _box(0.058,0.725,-1.976,0.018,0.25,0.026) _box(0.512,0.725,-1.976,0.018,0.25,0.026)
   ;; Light clusters.
   _dark("shell")
   _box(0.665,0.790,-1.970,0.26,0.165,0.02)
   _pane_lamp("shell","lamp_tail_l",[0.660,0.822,-1.984],[0.0,0.0,-1.0],0.235,0.070,[0.80,0.025,0.015],3)
   _pane_lamp("shell","signal_l",[0.722,0.752,-1.984],[0.0,0.0,-1.0],0.110,0.046,[0.95,0.36,0.02],2)
   _pane_lamp("shell","reverse_l",[0.598,0.752,-1.984],[0.0,0.0,-1.0],0.110,0.046,[0.84,0.86,0.90],2)
   ;; Deck lid.
   _body("boot")
   mut list rows=[]
   for z in [-1.415,-1.55,-1.68,-1.82,-1.955] {
      mut list row=[]
      for x in [0.0,0.24,0.48,0.717] { row=row.append([float(x),_deck_y(float(x),float(z)),float(z)]) }
      rows=rows.append(row)
   }
   _skin(rows,true)
   _return(rows[4],[0.0,-0.03,0.01])
   _return([rows[0][3],rows[1][3],rows[2][3],rows[3][3],rows[4][3]],[0.0,-0.03,0.0],true)
   ;; Mud flaps.
   _into("flap_l",RUBBER,0.028,0.028,0.031,true)
   _box(0.815,0.255,0.700,0.24,0.24,0.010,0.003)
   _box(0.830,0.240,-1.665,0.25,0.22,0.010,0.003)
}

fn _shove(list p) list { return [float(p[0])+0.004,p[1],float(p[2])+0.004] }

fn _deck_y(f64 x,f64 z) f64 {
   def f64 u=x/0.745
   float(_lip(z)[1])+0.016*(1.0-u*u)
}

;; ---- Cabin roof and glass --------------------------------------------------------
;; The leaning side of the cabin: t runs from the window sill to the roof edge.
fn _pane(f64 z,f64 t,f64 out=0.0) list { return [0.752-0.178*t-0.012*t*t+0.010*sin(3.14159265*t)+out,0.975+0.352*t+0.35*out,z] }

fn _screen(f64 x,f64 t,bool rear) list {
   ;; Windscreen (or rear screen) at x -1..1 of its width, t from sill to roof.
   def f64 half=rear ? 0.725-0.170*t : 0.728-0.168*t
   def f64 z=rear ? -1.405+0.745*t : 0.835-0.665*t
   def f64 bow=(rear ? -0.045 : 0.060)*(1.0-x*x)*(1.0-0.45*t)
   def f64 y=(rear ? 1.000 : 0.962)+(rear ? 0.334 : 0.374)*t+0.028*t*(1.0-x*x)
   return [half*x,y,z+bow]
}

fn _line(f64 a,f64 b,f64 t) f64 { a+(b-a)*t }

fn _cabin() {
   ;; Roof.
   _body("shell")
   mut list rows=[]
   for i in range(8) {
      def f64 k=float(i)/7.0,z=_line(0.172,-0.662,k)
      mut list row=[]
      for x in [0.0,0.33,0.66,1.0] {
         def f64 u=float(x)
         def f64 bow=_line(0.060,-0.045,k)*0.55*(1.0-u*u)
         row=row.append([0.560*u,1.336+0.028*(1.0-u*u)+0.012*sin(3.14159265*k),z+bow])
      }
      rows=rows.append(row.append([0.572,1.327,z]))
   }
   _skin(rows,true)
   ;; Roof scoop.
   _dark("shell",false)
   _tilted(0.0,1.392,0.03,0.30,0.050,0.16,0.10,0.014)
   ;; Side frames: pillars and rails around the two side windows.
   _body("shell")
   def n=4
   for i in range(n) {
      def f64 t0=float(i)/float(n),t1=float(i+1)/float(n)
      _frame(0.805,0.172,0.775,0.150,t0,t1)
      _frame(-0.440,-0.440,-0.505,-0.495,t0,t1)
      _frame(-1.145,-0.605,-1.405,-0.662,t0,t1)
   }
   _frame(0.775,0.150,-0.440,-0.440,0.955,1.0)
   _frame(-0.505,-0.495,-1.145,-0.605,0.90,1.0) _frame(-0.505,-0.495,-1.145,-0.605,0.0,0.05)
   ;; Pillars between the screens and the side.
   for i in range(n) {
      def f64 t0=float(i)/float(n),t1=float(i+1)/float(n)
      _quad(_screen(0.955,t0,false),_pane(_line(0.805,0.172,t0),t0),_pane(_line(0.805,0.172,t1),t1),_screen(0.955,t1,false))
      _quad(_pane(_line(-1.405,-0.662,t0),t0),_screen(0.955,t0,true),_screen(0.955,t1,true),_pane(_line(-1.405,-0.662,t1),t1))
   }
   ;; Cowl and the shelf behind the rear screen.
   _quad([0.0,_bonnet_y(0.0,0.865),0.862],[0.690,_bonnet_y(0.69,0.865),0.862],[0.70,0.940,0.845],[0.0,0.955,0.905])
   _dark("shell")
   _quad([0.0,0.945,0.895],[0.70,0.940,0.862],[0.752,0.975,0.805],[0.0,0.955,0.780])
   ;; Door window frame moves with the door.
   _body("door_l")
   for i in range(n) {
      def f64 t0=0.95*float(i)/float(n),t1=0.95*float(i+1)/float(n)
      _frame(0.770,0.180,0.735,0.145,t0,t1) _frame(-0.405,-0.405,-0.436,-0.436,t0,t1)
   }
   _frame(0.735,0.145,-0.405,-0.405,0.91,0.95) _frame(0.735,0.145,-0.405,-0.405,0.0,0.03)
   ;; Glass sits a little inside its frame.
   def f64 keep=_cell
   _cell=0.11
   _into("glass_door_l",GLASS,0.30,0.38,0.42,true)
   _window(0.735,0.145,-0.405,-0.405,0.03,0.91)
   _into("glass_quarter_l",GLASS,0.30,0.38,0.42,true)
   _window(-0.505,-0.495,-1.145,-0.605,0.05,0.90)
   for rear in [false,true] {
      _into(rear ? "glass_rear" : "glass_front",GLASS,0.30,0.38,0.42,true)
      mut list g=[]
      for i in range(7) {
         mut list row=[]
         for x in [0.0,0.25,0.50,0.75,0.955] { row=row.append(_screen(float(x),float(i)/6.0,rear)) }
         g=g.append(row)
      }
      _skin(g,!rear)
      ;; A black band hides the bonded edge.
      _dark("shell")
      mut list lo=[]
      mut list hi=[]
      for x in [0.0,0.25,0.50,0.75,0.955] { lo=lo.append(_lift(_screen(float(x),0.0,rear),rear)) hi=hi.append(_lift(_screen(float(x),0.045,rear),rear)) }
      _skin([lo,hi],!rear)
   }
   _cell=keep
   ;; Wipers.
   _dark("wipers",false)
   for s in [0.10,-0.42] {
      def f64 x=float(s)
      def a=_lift(_screen(x/0.72,0.03,false),false),b=_lift(_screen((x+0.36)/0.72,0.16,false),false)
      _tube(_lift(a,false),_lift(b,false),0.007,6)
      def m=[(float(a[0])+float(b[0]))*0.5,(float(a[1])+float(b[1]))*0.5+0.008,(float(a[2])+float(b[2]))*0.5+0.016]
      _tube([x+0.03,0.950,0.862],m,0.006,6)
   }
   ;; Aerial.
   _tube([0.0,1.372,-0.52],[0.0,1.61,-0.66],0.0035,5)
}

fn _lift(list p,bool rear) list { return [p[0],float(p[1])+0.004,float(p[2])+(rear ? -0.004 : 0.006)] }

fn _frame(f64 a0,f64 a1,f64 b0,f64 b1,f64 t0,f64 t1) {
   _quad(_pane(_line(a0,a1,t0),t0),_pane(_line(b0,b1,t0),t0),_pane(_line(b0,b1,t1),t1),_pane(_line(a0,a1,t1),t1))
   ;; Its inner face, seen from the seats.
   def ink=_ink,part=_part,twin=_twin
   def str group=_parts[_part][0]
   _into(group,TRIM,0.06,0.062,0.07,true)
   _quad(_pane(_line(b0,b1,t0),t0,-0.03),_pane(_line(a0,a1,t0),t0,-0.03),_pane(_line(a0,a1,t1),t1,-0.03),_pane(_line(b0,b1,t1),t1,-0.03))
   _ink=int(ink) _part=int(part) _twin=int(twin)
}

fn _window(f64 a0,f64 a1,f64 b0,f64 b1,f64 t0,f64 t1) {
   mut list rows=[]
   for i in range(6) {
      def f64 t=_line(t0,t1,float(i)/5.0)
      mut list row=[]
      for k in range(6) { row=row.append(_pane(_line(_line(a0,a1,t),_line(b0,b1,t),float(k)/5.0),t,-0.008)) }
      rows=rows.append(row)
   }
   _skin(rows,true)
}

fn _wing() {
   ;; Two blades between end plates on a pair of struts.
   _body("wing")
   for w in [[1.345,-2.045,0.34,0.030,0.13],[1.150,-1.975,0.24,0.022,0.17]] {
      def f64 y=float(w[0]),z=float(w[1]),c=float(w[2]),h=float(w[3]),a=float(w[4])
      mut list rows=[]
      for x in [0.0,0.2,0.4,0.6,0.80] {
         mut list row=[]
         for q in [[0.5,0.0],[0.47,0.45],[0.28,0.9],[0.0,0.80],[-0.30,0.45],[-0.5,0.10],[-0.5,-0.02],[-0.20,-0.35],[0.15,-0.62],[0.44,-0.40],[0.5,0.0]] {
            def f64 u=float(q[0])*c,v=float(q[1])*h
            row=row.append([float(x),y+v-u*sin(a),z+u*cos(a)+v*sin(a)])
         }
         rows=rows.append(row)
      }
      _skin(rows)
   }
   _dark("wing")
   def plate=[[1.42,-1.84],[1.42,-2.20],[1.30,-2.26],[1.09,-2.13],[1.05,-1.88],[1.20,-1.80]]
   mut list ring=[]
   for q in plate { ring=ring.append([0.80,float(q[0]),float(q[1])]) }
   for i in range(1,ring.len-1) {
      _flat3([0.812,ring[0][1],ring[0][2]],[0.812,ring[i+1][1],ring[i+1][2]],[0.812,ring[i][1],ring[i][2]])
      _flat3(ring[0],ring[i],ring[i+1])
   }
   for i in range(ring.len) {
      def p=ring[i],q=ring[(i+1)%ring.len]
      _quad(p,[0.812,p[1],p[2]],[0.812,q[1],q[2]],q)
   }
   _block([0.44,1.15,-1.86],[0.011,0.0,0.0],[0.0,0.195,-0.075],[0.0,0.0,0.085],0.004)
   _wing_trim(0.812,1.370,-2.211,1.174,-2.09)
}

fn _wing_trim(f64 x,f64 top,f64 rear,f64 lower,f64 lip) {
   ;; Dark lips along both trailing edges.
   _dark("wing",false)
   _box(0.0,top,rear,2.0*x-0.032,0.033,0.014,0.003)
   _box(0.0,lower,lip,2.0*x-0.032,0.021,0.013,0.003)
}

;; ---- Inside ------------------------------------------------------------------------
fn _inside(bool bare) {
   _cell=0.6
   if !bare {
      _into("cabin",TRIM,0.050,0.052,0.058,true)
      _cell=0.6
      ;; Floor, tunnel, bulkheads, and the plate under it all.
      _quad([0.0,0.255,-1.10],[0.0,0.255,0.86],[0.76,0.255,0.86],[0.76,0.255,-1.10])
      _quad([0.0,0.185,1.90],[0.0,0.185,-1.94],[0.78,0.185,-1.94],[0.78,0.185,1.90])
      _quad([0.0,0.255,0.86],[0.0,0.95,0.86],[0.76,0.95,0.86],[0.76,0.255,0.86])
      _quad([0.76,0.255,-1.10],[0.76,0.955,-1.12],[0.0,0.955,-1.12],[0.0,0.255,-1.10])
      _quad([0.0,0.955,-1.12],[0.752,0.955,-1.12],[0.752,0.985,-1.41],[0.0,0.985,-1.41])
      _box(0.0,0.315,-0.10,0.20,0.14,1.9,0.03)
      ;; Sides behind the doors and in the footwells.
      _quad([0.775,0.255,-1.10],[0.775,0.255,-0.44],[0.765,0.975,-0.44],[0.765,0.975,-1.10])
      _quad([0.755,0.255,0.655],[0.755,0.255,0.86],[0.755,0.975,0.86],[0.755,0.975,0.655])
      ;; Roof lining.
      _quad([0.0,1.322,-0.64],[0.545,1.302,-0.64],[0.545,1.302,0.16],[0.0,1.322,0.17])
   }
   ;; Dash: a slab with a hood over the dials and a panel of switches.
   _into("cabin",CLOTH,0.060,0.062,0.070,false)
   _tilted(0.0,0.865,0.690,1.47,0.18,0.26,0.0,0.035)
   _box(0.0,0.66,0.72,1.40,0.24,0.16,0.02)
   _box(0.36,0.945,0.600,0.40,0.022,0.17,0.008)
   _box(0.165,0.905,0.590,0.014,0.09,0.15,0.005) _box(0.555,0.905,0.590,0.014,0.09,0.15,0.005)
   _into("cabin",TRIM,0.11,0.115,0.125,false)
   _tilted(0.0,0.790,0.555,0.24,0.20,0.022,-0.12,0.006)
   _tilted(-0.36,0.870,0.556,0.50,0.10,0.016,0.0,0.006)
   _into("cabin",METAL,0.70,0.71,0.73,false)
   for i in range(6) { _box(-0.085+0.034*float(i),0.755,0.538,0.010,0.024,0.018,0.003) }
   _into("cabin",TRIM,0.75,0.10,0.04,false)
   _box(0.080,0.835,0.536,0.030,0.030,0.018,0.006)
   _into("cabin",TRIM,0.10,0.55,0.20,false)
   _box(-0.075,0.835,0.536,0.022,0.022,0.014,0.004)
   ;; Dials: black faces with a pale rim; the needles are drawn live.
   for g in GAUGES() {
      def f64 r=float(g[3])
      def p=[float(g[0]),float(g[1])+HEIGHT,float(g[2])]
      def f64 keep=_cell
      _into("cabin",TRIM,0.012,0.013,0.015,false)
      _lathe(p,[0.0,0.10,-1.0],[[-0.03,r],[0.002,r],[0.002,0.0]],24)
      _into("cabin",METAL,0.72,0.73,0.75,false)
      _lathe(p,[0.0,0.10,-1.0],[[-0.03,r*1.10],[0.006,r*1.10],[0.006,r],[0.0,r]],24)
      _into("cabin",TRIM,0.85,0.85,0.82,false)
      for i in range(9) {
         def f64 a=-2.2+4.4*float(i)/8.0
         _block([float(p[0])-sin(a)*r*0.82,float(p[1])+cos(a)*r*0.82,float(p[2])-0.0035+cos(a)*r*0.082],[cos(a)*0.0014,sin(a)*0.0014,0.0],[-sin(a)*r*0.09,cos(a)*r*0.09,cos(a)*r*0.009],[0.0,0.0,0.0008],0.0003)
      }
      _cell=keep
   }
   ;; Steering column, extinguisher, the driver's foot plate.
   _into("cabin",TRIM,0.08,0.082,0.09,false)
   _tube([0.36,0.785,0.195],[0.36,0.60,0.62],0.030,12)
   _into("cabin",METAL,0.55,0.56,0.58,true)
   _tilted(0.36,0.335,0.66,0.52,0.012,0.24,0.90,0.004)
   _into("cabin",TRIM,0.72,0.06,0.04,false)
   _lathe([-0.36,0.335,0.18],[1.0,0.0,0.0],[[-0.17,0.0],[-0.17,0.040],[-0.15,0.052],[0.15,0.052],[0.18,0.030],[0.20,0.0]],14)
   for s in [1.0,-1.0] { _seat(0.36*float(s)) }
   if !cage(_shell) {
      ;; The mirror above the dash.
      def f64 keep=_cell
      _cell=1.0
      _into("cabin",TRIM,0.05,0.052,0.058,false)
      _pod([0.0,1.150,0.255],[0.118,0.0,0.0],[0.0,0.030,0.006],[0.0,-0.004,0.020],0.42,24)
      _tube([0.0,1.160,0.262],[0.0,1.245,0.300],0.006,8)
      _into("cabin",METAL,0.70,0.75,0.79,false)
      _pod([0.0,1.1505,0.2475],[0.108,0.0,0.0],[0.0,0.023,0.0046],[0.0,-0.0006,0.003],1.0,24)
      _cell=keep
   }
   if !bare { _cage() }
   _cell=0.10
}

;; The line down the middle of a bucket seat, knees to crown: height, depth,
;; half width and how far its edges come round the driver.
fn _bucket() list {
   return [[0.372,0.030,0.195,0.015],[0.392,-0.030,0.220,0.040],[0.378,-0.150,0.232,0.055],[0.356,-0.270,0.236,0.065],[0.364,-0.370,0.236,0.080],
      [0.425,-0.445,0.236,0.100],[0.560,-0.485,0.238,0.112],[0.700,-0.520,0.236,0.105],[0.820,-0.547,0.212,0.075],[0.910,-0.565,0.168,0.042],
      [0.985,-0.580,0.140,0.045],[1.070,-0.598,0.134,0.055],[1.140,-0.613,0.112,0.030],[1.168,-0.622,0.070,0.006]]
}

;; A layer over that line: `share` of its width, front and back faces at
;; these distances off it.
fn _padding(f64 x,int from,int to,f64 share,f64 front,f64 rear) {
   def list way=_bucket()
   mut list rows=[]
   for i in range(from,to+1) {
      def list a=way[i>0 ? i-1 : 0]
      def list b=way[i<way.len-1 ? i+1 : i]
      def list c=way[i]
      def f64 ty=float(b[0])-float(a[0]),tz=float(b[1])-float(a[1]),l=1.0/sqrt(ty*ty+tz*tz)
      def f64 ny= -tz*l,nz=ty*l
      mut list row=[]
      for k in range(21) {
         ;; Eleven points across the front, then back behind it.
         def int e=k%20
         def f64 u=e<=10 ? 0.2*float(e)-1.0 : 1.0-0.2*float(e-10)
         def f64 rim=float(c[3])*_pow(abs(u)*share,2.7),off=(e<=10 ? front : rear*(1.0-_pow(abs(u),5.0))+front*_pow(abs(u),5.0))+rim
         row=row.append([x+float(c[2])*share*u,float(c[0])+ny*off,float(c[1])+nz*off])
      }
      if i==from { rows=rows.append(_middle(row)) }
      rows=rows.append(row)
      if i==to { rows=rows.append(_middle(row)) }
   }
   _closed(rows)
}

fn _middle(list row) list {
   mut f64 x=0.0,y=0.0,z=0.0
   def f64 n=1.0/float(row.len-1)
   for k in range(row.len-1) { def list p=row[k] x+=n*float(p[0]) y+=n*float(p[1]) z+=n*float(p[2]) }
   mut list out=[]
   for k in range(row.len) { out=out.append([x,y,z]) }
   out
}

fn _seat(f64 x) {
   ;; One moulded shell, padding laid in it, belts over the padding.
   def f64 keep=_cell
   _cell=1.0
   _into("cabin",TRIM,0.060,0.062,0.070,false)
   _padding(x,0,13,1.0,0.0,-0.034)
   ;; Inset cloth over a continuous shell, with a deeper neck pad.
   if _shell==4 || _shell==7 { _into("cabin",CLOTH,0.34,0.216,0.125,false) }
   elif _shell==6 || _shell==2 { _into("cabin",CLOTH,0.086,0.145,0.229,false) }
   else { _into("cabin",CLOTH,0.29,0.049,0.038,false) }
   _padding(x,1,4,0.73,0.031,-0.006)
   _padding(x,4,9,0.71,0.030,-0.006)
   _into("cabin",CLOTH,0.104,0.11,0.125,false)
   _padding(x,9,12,0.84,0.080,-0.004)
   _into("cabin",CLOTH,0.62,0.62,0.64,false)
   for sd in [1.0,-1.0] {
      mut list a=[],b=[]
      def list way=_bucket()
      for i in range(4,10) {
         def list c=way[i]
         def f64 lean=i<6 ? 0.010 : 0.0,y=float(c[0])+(i==4 ? 0.038 : 0.010),z=float(c[1])+(i==4 ? 0.034 : 0.039)+lean
         a=a.append([x+float(sd)*0.055,y,z]) b=b.append([x+float(sd)*0.100,y,z])
      }
      _skin([a,b],float(sd)>0.0) _skin([a,b],float(sd)<0.0)
   }
   _into("cabin",METAL,0.70,0.71,0.73,false)
   _box(x,0.412,-0.338,0.056,0.044,0.016,0.006)
   ;; Slides under the shell.
   _into("cabin",METAL,0.30,0.31,0.33,false)
   for sd in [1.0,-1.0] {
      def f64 rail=x+float(sd)*0.15
      _box(rail,0.275,-0.20,0.043,0.040,0.48,0.005)
      _box(rail,0.318,-0.215,0.032,0.052,0.406,0.005)
   }
   ;; Inner buckle beside the centre tunnel, within reach of either seat.
   def f64 latch=x+(x>0.0 ? -0.224 : 0.224)
   _dark("cabin",false)
   _box(latch,0.383,-0.254,0.044,0.139,0.064,0.009)
   _into("cabin",TRIM,0.75,0.044,0.024,false)
   _box(latch,0.456,-0.254,0.030,0.012,0.041,0.003)
   _cell=keep
}

fn _cage() {
   _into("cabin",ALLOY,0.80,0.81,0.83,true)
   def f64 r=0.019
   _pipe([[0.665,0.26,-0.80],[0.655,0.80,-0.80],[0.525,1.268,-0.655],[0.0,1.292,-0.655]],r)
   _pipe([[0.700,0.26,0.62],[0.690,0.92,0.655],[0.525,1.272,0.090],[0.0,1.296,0.098]],r)
   _tube([0.525,1.268,-0.655],[0.525,1.272,0.090],r)
   _tube([0.655,0.80,-0.80],[0.62,0.98,-1.30],r)
   _tube([0.700,0.36,0.60],[0.690,0.66,-0.79],r*0.9) _tube([0.700,0.66,0.62],[0.690,0.40,-0.79],r*0.9)
   _into("cabin",ALLOY,0.80,0.81,0.83,false)
   _tube([0.655,0.80,-0.80],[-0.525,1.268,-0.655],r*0.9) _tube([-0.655,0.80,-0.80],[0.525,1.268,-0.655],r*0.9)
   _tube([0.655,0.80,-0.80],[-0.655,0.80,-0.80],r*0.9)
}

;; ---- Loose controls, about their pivots -------------------------------------------
fn _controls() {
   _drop=0.0
   ;; Steering wheel in its own plane: x left, y up, z toward the driver is -z.
   _cell=1.0
   _into("steer",CLOTH,0.045,0.046,0.052,false)
   mut list rows=[]
   for i in range(61) {
      def f64 a=6.283185307179586*float(i%60)/60.0
      mut list row=[]
      ;; Flat at the bottom, thicker where the hands lie, with a thumb rest.
      def f64 R=STEER_R*(cos(a)< -0.80 ? 0.80/ -cos(a) : 1.0),off=abs(abs(a-3.14159265)-1.75)
      def f64 grip=off<0.42 ? 0.5+0.5*cos(off*7.48) : 0.0,tube=0.0152+0.0026*grip
      for k in range(13) {
         def f64 b=6.283185307179586*float(k%12)/12.0,q=R-0.0012*grip+tube*cos(b)
         row=row.append([-sin(a)*q,cos(a)*q,-tube*1.08*sin(b)])
      }
      rows=rows.append(row)
   }
   _skin(rows,true)
   _into("steer",TRIM,0.80,0.30,0.05,false)
   _box(0.0,STEER_R,0.0,0.016,0.0335,0.0360,0.010)
   ;; Three spokes, each two rails that meet at the rim round a slot.
   _into("steer",METAL,0.115,0.12,0.13,false)
   for a in [1.45,-1.45,3.14159265] {
      def f64 c=cos(float(a)),s=sin(float(a))
      for sd in [1.0,-1.0] {
         def f64 w=0.0165*float(sd),n=0.0075*float(sd)
         _block([-s*0.098+c*0.5*(w+n),c*0.098+s*0.5*(w+n),0.006],[c*0.0052,s*0.0052,0.0],[-s*0.067+c*0.5*(n-w),c*0.067+s*0.5*(n-w),-0.004],[0.0,0.0,0.0036],0.0016)
      }
      _block([-s*0.150,c*0.150,0.003],[c*0.0135,s*0.0135,0.0],[-s*0.014,c*0.014,0.0],[0.0,0.0,0.0038],0.0016)
      _block([-s*0.052,c*0.052,0.009],[c*0.0205,s*0.0205,0.0],[-s*0.014,c*0.014,0.0],[0.0,0.0,0.0042],0.0016)
   }
   ;; Boss, its six bolts and the horn push.
   _into("steer",TRIM,0.07,0.072,0.08,false)
   _lathe([0.0,0.0,0.026],[0.0,0.0,-1.0],[[0.0,0.0],[0.0,0.032],[0.016,0.047],[0.026,0.046],[0.030,0.040],[0.030,0.026],[0.024,0.024],[0.024,0.0]],32)
   _into("steer",METAL,0.62,0.63,0.65,false)
   for i in range(6) { def f64 a=1.0471976*(float(i)+0.5) _lathe([-sin(a)*0.0345,cos(a)*0.0345,-0.003],[0.0,0.0,-1.0],[[0.0,0.0038],[0.0035,0.0034],[0.0035,0.0]],8) }
   _into("steer",TRIM,0.74,0.10,0.04,false)
   _lathe([0.0,0.0,0.003],[0.0,0.0,-1.0],[[0.0,0.0215],[0.005,0.0210],[0.0085,0.0160],[0.0100,0.0080],[0.0104,0.0]],24)
   ;; Shift paddles behind the spokes.
   _into("steer",ALLOY,0.70,0.71,0.73,false)
   for sd in [1.0,-1.0] { _pod([float(sd)*0.108,0.018,0.030],[0.036,0.0,0.0],[-0.006*float(sd),0.030,0.0],[0.0,0.0,0.0034],1.0,16) }
   _into("needle",TRIM,1.0,0.19,0.035,false)
   _box(0.0,0.016,0.0,0.0038,0.042,0.002,0.0004)
   ;; Gear lever: stalk, gaiter, knob.
   _into("lever",METAL,0.62,0.63,0.65,false)
   _tube([0.0,-0.02,0.0],[0.0,0.235,0.0],0.0075,8)
   _into("lever",CLOTH,0.055,0.056,0.062,false)
   _lathe([0.0,-0.03,0.0],[0.0,1.0,0.0],[[0.0,0.055],[0.03,0.040],[0.07,0.016],[0.09,0.009]],12)
   _into("lever",ALLOY,0.86,0.86,0.84,false)
   _lathe([0.0,0.225,0.0],[0.0,1.0,0.0],[[0.0,0.010],[0.010,0.020],[0.028,0.025],[0.044,0.020],[0.052,0.0]],14)
   ;; Pedals hang from a rod; each is its own group.
   for i in range(3) {
      _into(i==0 ? "pedal_0" : (i==1 ? "pedal_1" : "pedal_2"),METAL,0.58,0.59,0.61,false)
      _tube([0.0,0.0,0.0],[0.0,-0.135,-0.030],0.007,6)
      _tilted(0.0,-0.155,-0.036,i==0 ? 0.052 : 0.066,i==0 ? 0.105 : 0.070,0.009,-0.35,0.003)
   }
}

;; Open space frame. The left side remains clear between the step and
;; top rail so the walking rig can climb in. Dimensions are local metres.
fn _spaceframe() {
   _cell=0.5 _drop=0.0
   _body("frame")
   _hoop([[0.57,0.12,-1.95],[0.69,0.38,-0.65],[0.64,0.91,-0.59],[0.60,0.97,-0.49],[0.60,0.97,0.20],[0.69,0.48,0.67],[0.565,0.16,1.965]],0.041,16)
   _hoop([[0.57,0.12,-1.95],[0.56,-0.17,-1.45],[0.68,-0.21,-0.62],[0.68,-0.21,0.67],[0.56,-0.17,1.45],[0.565,0.16,1.965]],0.048,16)
   _tube([0.68,-0.21,-0.62],[0.69,0.38,-0.65],0.045)
   _tube([0.68,-0.21,0.67],[0.69,0.48,0.67],0.045)
   _tube([0.64,0.91,-0.59],[0.54,0.23,-1.57],0.039)
   if _shell==0 { _hoop([[0.68,-0.18,-0.59],[0.82,-0.30,-0.41],[0.82,-0.30,0.41],[0.68,-0.18,0.59]],0.032) }
   _body("frame",false)
   for p in [[0.60,0.97,-0.49],[0.60,0.97,0.20],[0.69,0.48,0.67],[0.69,0.38,-0.65],[0.56,-0.17,-1.45],[0.56,-0.17,1.45]] {
      _tube(p,[-float(p[0]),p[1],p[2]],0.039,10)
   }
   _into("frame",METAL,0.24,0.275,0.30,true)
   _tube([0.60,0.97,0.20],[-0.60,0.97,-0.49],0.023)
   _tube([0.64,0.91,-0.59],[-0.68,-0.21,-0.62],0.026)
   for sign in [1.0,-1.0] {
      def f64 s=float(sign)
      if _shell==0 {
         ;; Mount the coilovers on a triangulated bulkhead over each axle.
         def f64 z=s>0.0 ? 1.14 : -1.22
         _tube([0.0,0.34,z],[0.46,0.34,z],0.033)
         _tube([0.46,0.34,z],[0.69,s>0.0 ? 0.48 : 0.38,0.66*s],0.029)
         _tube([0.46,0.34,z],[0.56,-0.17,1.45*s],0.035)
         _tube([0.46,0.34,z],[0.68,-0.21,0.66*s],0.029)
         _tube([0.46,0.34,z],[0.46,-0.17,z],0.034)
         _tube([0.46,-0.17,z],[0.0,-0.17,z],0.032)
         _tube([0.46,-0.17,z],[0.56,-0.17,1.45*s],0.032)
         _tube([0.46,-0.17,z],[0.68,-0.21,0.66*s],0.032)
         continue
      }
      _tube([0.68,-0.21,0.66*s],[0.56,0.23,1.48*s],0.031)
      _tube([0.56,-0.17,1.45*s],[0.69,0.41,0.66*s],0.031)
      _tube([0.56,0.23,1.48*s],[0.56,-0.17,1.45*s],0.038)
      _tube([0.56,0.23,1.48*s],[0.52,0.42,1.48*s],0.042)
      _tube([0.52,0.42,1.48*s],[0.69,0.41,0.66*s],0.028)
   }
   if _shell==0 {
      _tube([0.56,-0.17,1.45],[0.435,0.30,1.54],0.024)
      _tube([0.435,0.30,1.54],[0.46,0.34,1.14],0.024)
   } else { _tube([0.69,0.48,0.67],[-0.52,0.16,1.93],0.023) }
   _into("frame",TRIM,0.066,0.075,0.09,false)
   _box(0.0,-0.199,0.03,1.34,0.05,1.37)
   _box(0.0,-0.097,0.03,0.21,0.18,1.34,0.025)
   _box(0.0,0.12,1.54,0.89,0.42,0.16,0.035)
   _into("radiator",METAL,0.32,0.36,0.38,false)
   for i in range(13) { _box(0.0,-0.036+0.026*float(i),1.63,0.83,0.009,0.016,0.002) }
   ;; Nerf bars, headlight pods, brake lights and reversing lights.
   if _shell!=0 { _engine() return }
   for sign in [1.0,-1.0] {
      def f64 s=float(sign)
      _dark(s>0.0 ? "bumper_f" : "bumper_r",false)
      _hoop([[-0.56,-0.12,1.52*s],[-0.595,0.08,1.95*s],[-0.555,0.19,2.0*s],[0.555,0.19,2.0*s],[0.595,0.08,1.95*s],[0.56,-0.12,1.52*s]],0.045,16)
      _tube([-0.585,0.045,1.905*s],[0.585,0.045,1.905*s],0.035,16)
   }
   if _shell==0 {
      _dark("bumper_f",false)
      _box(0.0,0.269,1.881,1.051,0.187,0.085,0.039)
      _into("bumper_f",METAL,0.30,0.33,0.36)
      for k in range(4) { _box(0.0,0.228+0.033*float(k),1.928,0.269,0.011,0.022) }
      _lamp("bumper_f","lamp_head_l",0.42,0.31,1.95,0.105)
      _lamp("bumper_f","lamp_fog_l",0.235,0.285,1.95,0.075)
      _into("bumper_f",METAL,0.28,0.31,0.34)
      _tilted(0.0,-0.058,1.809,0.873,0.032,0.439,-0.54,0.014)
   }
   _dark("bumper_r")
   _box(0.315,0.195,-2.030,0.344,0.096,0.050,0.012)
   for x in [0.215,0.415] { _tube([x,0.045,-1.915],[x,0.17,-1.99],0.014,10) }
   _pane_lamp("bumper_r","lamp_tail_l",[0.3075,0.195,-2.056],[0.0,0.0,-1.0],0.158,0.060,[0.90,0.03,0.015],3)
   _pane_lamp("bumper_r","reverse_l",[0.188,0.195,-2.056],[0.0,0.0,-1.0],0.056,0.060,[0.84,0.87,0.92],3)
   _pane_lamp("bumper_r","signal_l",[0.4350,0.195,-2.056],[0.0,0.0,-1.0],0.072,0.060,[1.0,0.39,0.01],3)
   _engine()
}

fn _sweep(list way,f64 r,int sides) {
   ;; A tube along a path. The frame is carried forward so it never twists.
   mut list side=[1.0,0.0,0.0],rows=[]
   for i in range(way.len) {
      def a=way[i>0 ? i-1 : 0],b=way[i+1<way.len ? i+1 : i],at=way[i]
      def d=_unit([float(b[0])-float(a[0]),float(b[1])-float(a[1]),float(b[2])-float(a[2])])
      if i==0 { side=_unit(_cross(abs(float(d[1]))<0.9 ? [0.0,1.0,0.0] : [1.0,0.0,0.0],d)) }
      def up=_unit(_cross(d,side))
      side=_unit(_cross(up,d))
      mut list ring=[]
      for k in range(sides+1) {
         def f64 q=6.283185307179586*float(k%sides)/float(sides)
         ring=ring.append(_mix3(at,side,r*cos(q),up,r*sin(q),d,0.0))
      }
      rows=rows.append(ring)
   }
   def f64 keep=_cell
   _cell=9.0
   _skin(rows,true)
   _cell=keep
}

fn _bend(list pts,f64 r,int sides=10) {
   "A swept tube through every point, for headers and hoses."
   mut list way=[]
   for i in range(pts.len-1) {
      def a=pts[i>0 ? i-1 : 0],b=pts[i],c=pts[i+1],d=pts[i+2<pts.len ? i+2 : pts.len-1]
      for k in range(5) {
         def f64 t=float(k)/5.0,t2=t*t,t3=t2*t
         mut list p=[]
         for j in range(3) {
            def f64 pa=float(a[j]),pb=float(b[j]),pc=float(c[j]),pd=float(d[j])
            p=p.append(0.5*(2.0*pb+(pc-pa)*t+(2.0*pa-5.0*pb+4.0*pc-pd)*t2+(3.0*pb-pa-3.0*pc+pd)*t3))
         }
         way=way.append(p)
      }
   }
   way=way.append(pts[pts.len-1])
   _sweep(way,r,sides)
}

fn _hoop(list pts,f64 r,int sides=16) {
   "Frame tube bent on a mandrel: straight runs joined by short arcs."
   mut list way=[pts[0]]
   for i in range(1,pts.len-1) {
      def a=pts[i-1],b=pts[i],c=pts[i+1]
      def f64 u=low(0.40,0.085/high(1e-6,_gap(a,b))),v=low(0.40,0.085/high(1e-6,_gap(b,c)))
      for k in range(6) {
         def f64 t=float(k)/5.0,wa=(1.0-t)*(1.0-t)*u,wc=t*t*v
         mut list p=[]
         for j in range(3) { p=p.append(float(b[j])+wa*(float(a[j])-float(b[j]))+wc*(float(c[j])-float(b[j]))) }
         way=way.append(p)
      }
   }
   way=way.append(pts[pts.len-1])
   _sweep(way,r,sides)
}

;; A vee-eight lying in the tail: crankcase, two banks at 40 degrees with
;; ribbed covers, a plenum on eight runners, equal headers, one belt.
fn _engine() {
   def f64 keep=_cell
   _cell=9.0
   def f64 c=0.766,k=0.643
   _into("engine",METAL,0.23,0.245,0.265,false)
   _box(0.0,0.055,-1.26,0.31,0.27,0.74,0.035)
   _into("engine",METAL,0.13,0.14,0.155,false)
   _box(0.0,-0.125,-1.28,0.27,0.11,0.66,0.03)
   for i in range(7) { _box(0.0,-0.125,-1.01-0.09*float(i),0.292,0.075,0.012,0.004) }
   _box(0.0,0.055,-1.655,0.35,0.31,0.06,0.03)
   ;; Banks, authored on the left and mirrored.
   _into("engine",METAL,0.27,0.285,0.305,true)
   _block([0.147,0.228,-1.26],[c*0.086,-k*0.086,0.0],[k*0.100,c*0.100,0.0],[0.0,0.0,0.335],0.012)
   _into("engine",METAL,0.60,0.62,0.65,true)
   _block([0.246,0.346,-1.26],[c*0.094,-k*0.094,0.0],[k*0.048,c*0.048,0.0],[0.0,0.0,0.345],0.010)
   _into("engine",TRIM,0.58,0.035,0.030,true)
   _block([0.298,0.408,-1.26],[c*0.072,-k*0.072,0.0],[k*0.034,c*0.034,0.0],[0.0,0.0,0.330],0.018)
   for n in [-1.5,-0.5,0.5,1.5] {
      def f64 q=float(n)*0.026
      _block([0.322+c*q,0.437-k*q,-1.26],[c*0.0045,-k*0.0045,0.0],[k*0.006,c*0.006,0.0],[0.0,0.0,0.285],0.002)
   }
   _into("engine",METAL,0.74,0.76,0.78,true)
   for z in [-0.965,-1.555] { for q in [-0.055,0.055] {
         _tube([0.318+c*float(q),0.432-k*float(q),z],[0.326+c*float(q),0.441-k*float(q),z],0.009,6)
      } }
   _dark("engine")
   _tube([0.322,0.437,-1.03],[0.342,0.461,-1.03],0.027,16)
   for i in range(4) {
      ;; Plug leads run from the head to a loom along the cover.
      def f64 z= -1.015-0.163*float(i)
      _bend([[0.322,0.302,z],[0.385,0.345,z],[0.390,0.395,z-0.012],[0.366,0.408,z-0.025]],0.0065,6)
   }
   _tube([0.366,0.408,-0.985],[0.366,0.408,-1.57],0.010,8)
   ;; Plenum, runners, throttle and a pleated filter.
   _into("engine",METAL,0.68,0.70,0.73,false)
   _box(0.0,0.500,-1.25,0.185,0.095,0.62,0.035)
   for i in range(5) { _box(0.0,0.551,-1.05-0.10*float(i),0.120,0.010,0.018,0.004) }
   _into("engine",METAL,0.56,0.58,0.61,true)
   for i in range(4) {
      def f64 z= -1.015-0.163*float(i)
      _bend([[0.070,0.490,z],[0.128,0.478,z],[0.170,0.428,z],[0.186,0.385,z]],0.027,12)
   }
   _into("engine",METAL,0.72,0.74,0.77,false)
   _lathe([0.0,0.500,-1.55],[0.0,0.0,-1.0],[[0.0,0.0],[0.0,0.057],[0.035,0.057],[0.040,0.050],[0.075,0.050],[0.080,0.058],[0.095,0.058],[0.095,0.0]],24)
   _dark("engine",false)
   mut list pleats=[]
   for i in range(25) {
      def f64 t=float(i)/24.0
      pleats=pleats.append([0.010+0.150*t,(0.074-0.018*t)*(i%2==0 ? 1.0 : 0.90)])
   }
   _lathe([0.0,0.500,-1.64],[0.0,0.0,-1.0],[[0.0,0.0],[0.0,0.072],[0.010,0.074]],24)
   _lathe([0.0,0.500,-1.64],[0.0,0.0,-1.0],pleats,24)
   _into("engine",TRIM,0.58,0.035,0.030,false)
   _lathe([0.0,0.500,-1.80],[0.0,0.0,-1.0],[[0.0,0.058],[0.016,0.056],[0.022,0.046],[0.022,0.0]],24)
   ;; Headers: four equal pipes a side, gathered into one muffler.
   for i in range(4) {
      def f64 z= -1.015-0.163*float(i),q=float(i)
      def f64 a=0.785398+1.570796*q
      def f64 ex=0.352+0.024*cos(a),ey=-0.110+0.024*sin(a)
      _into("engine",METAL,0.62,0.50,0.38,true)
      _bend([[0.316,0.268,z],[0.392,0.226,z-0.006],[0.432,0.140,z-0.025],[0.420,0.045,z-0.050],[ex,ey,-1.665],[ex,ey,-1.70]],0.0215,10)
      _into("engine",METAL,0.60,0.62,0.65,true)
      _block([0.314,0.270,z],[c*0.006,-k*0.006,0.0],[k*0.036,c*0.036,0.0],[0.0,0.0,0.046],0.003)
   }
   _into("engine",METAL,0.58,0.55,0.51,true)
   _lathe([0.352,-0.110,-1.67],[0.0,0.0,-1.0],[[0.0,0.0],[0.0,0.056],[0.045,0.052],[0.085,0.040],[0.105,0.040],[0.125,0.070],[0.140,0.075],[0.310,0.075],[0.325,0.068],[0.330,0.044],[0.372,0.044],[0.374,0.038]],28)
   ;; Rolled steel lips around dark bores, with two straps per silencer.
   _into("engine",TRIM,0.012,0.014,0.017,true)
   _lathe([0.352,-0.110,-1.67],[0.0,0.0,-1.0],[[0.374,0.038],[0.300,0.036],[0.300,0.0]],28)
   _into("engine",METAL,0.38,0.40,0.42,true)
   for z in [-1.84,-1.95] {
      _lathe([0.352,-0.110,z],[0.0,0.0,1.0],[[-0.012,0.074],[-0.009,0.079],[0.009,0.079],[0.012,0.074]],20)
      _tube([0.352,-0.034,z],[0.352,0.030,-1.905],0.010,8)
   }
   ;; Front drive: crank, alternator, pump and idler under one belt.
   _into("engine",METAL,0.66,0.68,0.71,false)
   def wheels=[[0.0,0.000,0.070],[0.190,0.130,0.042],[0.095,0.305,0.040],[-0.130,0.265,0.052],[-0.180,0.085,0.034]]
   for w in wheels {
      def f64 r=float(w[2])
      _lathe([w[0],w[1],-0.905],[0.0,0.0,1.0],[[-0.020,r],[-0.014,r],[-0.009,r-0.008],[0.009,r-0.008],[0.014,r],[0.020,r],[0.020,r-0.012],[0.010,r-0.016],[0.010,0.016],[0.026,0.014],[0.026,0.0]],24)
   }
   _into("engine",METAL,0.30,0.32,0.35,false)
   _tube([0.190,0.130,-0.925],[0.190,0.130,-1.045],0.062,20)
   _into("engine",TRIM,0.025,0.026,0.030,false)
   for i in range(wheels.len) {
      ;; Outer tangent between neighbours, counter-clockwise from the crank.
      def a=wheels[i],b=wheels[(i+1)%wheels.len]
      def f64 dx=float(b[0])-float(a[0]),dy=float(b[1])-float(a[1]),l=sqrt(dx*dx+dy*dy)
      def f64 ux=dx/l,uy=dy/l,lean=(float(a[2])-float(b[2]))/l,flat=sqrt(1.0-lean*lean)
      def f64 nx=uy*flat+ux*lean,ny= -ux*flat+uy*lean
      def f64 x0=float(a[0])+nx*float(a[2]),y0=float(a[1])+ny*float(a[2]),x1=float(b[0])+nx*float(b[2]),y1=float(b[1])+ny*float(b[2])
      _block([0.5*(x0+x1),0.5*(y0+y1),-0.905],[0.0,0.0,0.011],[nx*0.004,ny*0.004,0.0],[0.5*(x1-x0),0.5*(y1-y0),0.0],0.001)
   }
   ;; Ribbed rear cover, inspection plug and perimeter fasteners.
   _into("engine",METAL,0.35,0.38,0.40,false)
   _lathe([0.0,0.048,-1.682],[0.0,0.0,-1.0],[[0.0,0.135],[0.016,0.135],[0.035,0.106],[0.035,0.0]],16)
   _into("engine",METAL,0.64,0.66,0.68,false)
   for i in range(8) {
      def f64 a=0.785398*float(i)
      _tube([0.119*cos(a),0.048+0.119*sin(a),-1.698],[0.119*cos(a),0.048+0.119*sin(a),-1.713],0.010,6)
   }
   _tube([0.0,0.048,-1.716],[0.0,0.048,-1.73],0.032,6)
   ;; A cast sump flange with a recessed drain and folded stone guard.
   _into("engine",METAL,0.38,0.406,0.43,false)
   _box(0.0,-0.085,-1.28,0.338,0.019,0.701,0.007)
   _tube([0.0,-0.174,-1.53],[0.0,-0.194,-1.53],0.023,6)
   _into("engine",METAL,0.58,0.61,0.64,true)
   for z in [-1.57,-1.345,-1.12,-0.98] {
      _tube([0.153,-0.084,z],[0.153,-0.103,z],0.010,6)
   }
   if _shell==4 || _shell==7 {
      _into("frame",METAL,0.207,0.226,0.249,false)
      _box(0.0,-0.229,-1.257,0.712,0.025,0.846,0.010)
      _tilted(0.0,-0.187,-1.752,0.712,0.025,0.173,0.52,0.009)
      _into("frame",METAL,0.31,0.33,0.352,true)
      _box(0.347,-0.192,-1.26,0.018,0.082,0.809,0.007)
      for x in [0.075,0.222] { _box(x,-0.246,-1.285,0.040,0.014,0.625,0.006) }
   }
   ;; Mounts down to the floor rails.
   _into("engine",METAL,0.16,0.18,0.205,true)
   _tube([0.150,-0.040,-1.05],[0.300,-0.150,-1.05],0.022,10) _tube([0.150,-0.040,-1.50],[0.300,-0.150,-1.50],0.022,10)
   _cell=keep
}

;; Hoses, oil coolers, braced subframe and
;; serviceable tow eyes. Keep the centre of the cage open above the driver.
fn _plumbing() {
   _cell=1.0 _drop=0.0
   ;; Coolant hoses from the pump to the rails, and an oil cooler a side.
   _dark("engine")
   _bend([[0.130,0.160,-0.930],[0.215,0.205,-0.850],[0.330,0.130,-0.800],[0.400,-0.040,-0.760],[0.400,-0.165,-0.700]],0.019,10)
   _into("engine",METAL,0.60,0.62,0.65,true)
   for i in range(9) { _box(0.485,0.085+0.017*float(i),-1.42,0.050,0.006,0.200,0.002) }
   _box(0.485,0.155,-1.315,0.056,0.165,0.014,0.004) _box(0.485,0.155,-1.525,0.056,0.165,0.014,0.004)
   _body("frame")
   _tube([0.56,0.23,-1.48],[0.31,0.045,-1.890],0.025)
   _tube([0.54,0.19,1.58],[0.20,0.045,1.900],0.022)
   _into("frame",METAL,0.63,0.66,0.69,true)
   for s in [-1.0,1.0] {
      if _shell==0 {
         def f64 z=float(s)>0.0 ? 1.14 : -1.22
         _tube([0.46,0.34,z-0.049],[0.46,0.34,z+0.049],0.047,10)
         continue
      }
      _tube([0.48,0.42,1.48*float(s)],[0.57,0.42,1.48*float(s)],0.056,10)
   }
   _dark("frame")
   if _shell!=0 { return }
   _box(0.59,0.986,0.16,0.089,0.089,0.107)
   _dark("frame",false)
   _box(0.0,1.007,0.20,1.23,0.082,0.083,0.018)
   _into("lamp_fog_l",LAMP,0.99,0.85,0.54,true)
   for i in range(8) { _box(0.038+0.073*float(i),1.008,0.246,0.059,0.043,0.01,0.004) }
}

fn _gates() {
   _body("door_l")
   _hoop([[0.69,0.27,0.64],[0.715,0.15,0.24],[0.715,0.15,-0.36],[0.69,0.28,-0.60]],0.032,10)
   _hoop([[0.69,-0.13,0.64],[0.715,-0.135,-0.43],[0.69,0.28,-0.60]],0.026)
   _tube([0.69,-0.13,0.64],[0.715,0.15,-0.36],0.023)
   _into("door_l",METAL,0.40,0.44,0.50,true)
   _tube([0.69,-0.17,0.64],[0.69,0.32,0.64],0.049,12)
   _box(0.71,0.26,-0.56,0.085,0.11,0.13)
   _dark("door_l")
   _tube([0.715,0.15,-0.25],[0.715,0.15,0.12],0.038)
}

;; ---- Coachwork over the tube frame ------------------------------------------------
;; Four closed bodies share these tools. A body is a table of lines, nose to
;; tail, and two wheel openings; doors, wings, quarters, bonnet and bumpers
;; are all cut from that one surface, so neighbouring panels meet flush.
mut list _lines=[]
mut list _wells=[]

fn _form(int shell) {
   ;; Rows: z, half width at the waist, shoulder height, sill height.
   ;; Wells: axle z, centre y, radius, how far the arch swells, over what reach.
   if shell==4 {
      _lines=[[2.00,0.800,0.500,-0.120],[1.86,0.846,0.514,-0.200],[1.39,0.868,0.522,-0.250],[0.64,0.850,0.508,-0.250],[-0.57,0.850,0.496,-0.250],[-1.53,0.868,0.492,-0.250],[-1.88,0.862,0.488,-0.220],[-2.02,0.846,0.484,-0.150]]
      _wells=[[1.39,-0.275,0.476,0.062,0.150],[-1.53,-0.275,0.476,0.062,0.150]]
   } elif shell==5 {
      _lines=[[2.08,0.860,0.560,-0.060],[1.65,0.935,0.584,-0.150],[0.64,0.860,0.500,-0.230],[-0.57,0.860,0.486,-0.230],[-1.65,0.950,0.572,-0.150],[-2.08,0.890,0.560,-0.060]]
      _wells=[[1.65,-0.475,0.860,0.055,0.110],[-1.65,-0.475,0.860,0.055,0.110]]
   } elif shell==6 {
      _lines=[[1.96,0.815,0.268,-0.250],[1.62,0.905,0.412,-0.262],[1.19,0.930,0.458,-0.270],[0.64,0.800,0.425,-0.270],[0.02,0.785,0.330,-0.270],[-0.57,0.830,0.430,-0.270],[-1.24,0.950,0.470,-0.270],[-1.70,0.910,0.462,-0.200],[-1.98,0.850,0.440,-0.045]]
      _wells=[[1.19,-0.080,0.372,0.078,0.115],[-1.24,-0.080,0.376,0.078,0.115]]
   } else {
      _lines=[[1.96,0.810,0.375,-0.080],[1.72,0.905,0.440,-0.170],[1.31,0.965,0.482,-0.215],[0.64,0.815,0.425,-0.235],[-0.57,0.830,0.415,-0.235],[-1.36,0.985,0.480,-0.215],[-1.80,0.930,0.460,-0.170],[-2.02,0.870,0.440,-0.080]]
      _wells=[[1.31,-0.185,0.468,0.112,0.150],[-1.36,-0.185,0.470,0.112,0.150]]
   }
}

fn _along(f64 z,int k) f64 {
   "One of the body lines at z, on a smooth curve through the table."
   def int last=_lines.len-1
   mut int i=0
   while i<last-1 && z<float(_lines[i+1][0]) { i+=1 }
   def a=_lines[i>0 ? i-1 : 0],b=_lines[i],c=_lines[i+1],d=_lines[i+2<=last ? i+2 : last]
   def f64 z0=float(b[0]),z1=float(c[0]),p=float(b[k]),q=float(c[k]),span=z1-z0
   def f64 t=low(1.0,high(0.0,(z-z0)/span)),t2=t*t,t3=t2*t
   def f64 m0=i>0 ? (q-float(a[k]))/(z1-float(a[0]))*span : q-p,m1=i+2<=last ? (float(d[k])-p)/(float(d[0])-z0)*span : q-p
   (2.0*t3-3.0*t2+1.0)*p+(t3-2.0*t2+t)*m0+(3.0*t2-2.0*t3)*q+(t3-t2)*m1
}

fn _skin_x(f64 z,f64 y) f64 {
   "Half width of the body there: tucked in at the sill, swollen about the wheels."
   def f64 sill=_along(z,3),u=low(1.0,high(0.0,(y-sill)/(_along(z,2)-sill)))
   def f64 tuck=high(0.0,0.45-u),lean=high(0.0,u-0.55)
   mut f64 x=_along(z,1)-0.26*tuck*tuck-0.16*lean*lean
   for w in _wells {
      def f64 dz=z-float(w[0]),dy=y-float(w[1])
      def f64 q=high(0.0,sqrt(dz*dz+dy*dy)-float(w[2]))/float(w[4])
      if q<3.0 { x+=float(w[3])*exp(-q*q) }
   }
   x
}

def f64 ROLL=0.045

fn _inner(f64 z) f64 {
   "Where a wing's flat top ends and the bonnet or deck begins."
   low(0.635,_along(z,1)-0.17)
}

fn _crest(f64 z) f64 { "Height of the wing tops, where the bonnet lies." _along(z,2)+ROLL }

fn _column(f64 z,f64 foot,bool top) list {
   ;; One rib of the side: up from `foot`, round the shoulder, then inward.
   def f64 high_=_along(z,2),from=low(foot,high_-0.03)
   mut list out=[]
   for i in range(11) { def f64 y=from+(high_-from)*float(i)/10.0 out=out.append([_skin_x(z,y),y,z]) }
   if !top { return out }
   def f64 x=_skin_x(z,high_)
   for i in range(1,5) {
      def f64 a=0.3926990817*float(i)
      out=out.append([x-ROLL*(1.0-cos(a)),high_+ROLL*sin(a),z])
   }
   def f64 to=_inner(z),edge=x-ROLL
   out.append([0.5*(edge+to),high_+ROLL+0.003,z]).append([to,high_+ROLL,z])
}

fn _flankside(f64 z0,f64 z1,int well) {
   ;; The side from z0 back to z1, opened round a wheel. Laid down in the
   ;; current ink; the arch gets a rolled lip and a dark liner behind it.
   def f64 keep=_cell
   _cell=1.0
   def list cut=_wells[well]
   def f64 r=float(cut[2]),cz=float(cut[0]),cy=float(cut[1])
   mut f64 fore=z0,aft=z0
   if r>0.0 {
      ;; Meet the sill where the circle does, or drop straight to it.
      mut f64 a0=0.0,a1=3.141592653589793
      def f64 dip0=_along(cz+r,3)-cy,dip1=_along(cz-r,3)-cy
      if dip0>0.0 { a0=_angle(sqrt(high(1e-6,r*r-dip0*dip0)),dip0) }
      if dip1>0.0 { a1=_angle(-sqrt(high(1e-6,r*r-dip1*dip1)),dip1) }
      if cz+r*cos(a0)>z0 { a0=_angle(z0-cz,sqrt(high(1e-6,r*r-(z0-cz)*(z0-cz)))) }
      if cz+r*cos(a1)<z1 { a1=_angle(z1-cz,sqrt(high(1e-6,r*r-(z1-cz)*(z1-cz)))) }
      fore=cz+r*cos(a0) aft=cz+r*cos(a1)
      mut list rows=[],lip=[],fold=[],wall=[],deep=[],over=[]
      for i in range(29) {
         def f64 a=a0+(a1-a0)*float(i)/28.0,z=cz+r*cos(a),y=cy+r*sin(a),x=_skin_x(z,y)
         rows=rows.append(_column(z,y,true))
         lip=lip.append([x,y,z]) fold=fold.append([x-0.020,cy+(r-0.014)*sin(a),cz+(r-0.014)*cos(a)])
         wall=wall.append([x-0.055,cy+(r+0.004)*sin(a),cz+(r+0.004)*cos(a)])
         deep=deep.append([low(0.56,x-0.10),cy+(r+0.010)*sin(a),cz+(r+0.010)*cos(a)])
         ;; Its far side, a little further out so the two never fight.
         over=over.append([low(0.56,x-0.10),cy+(r+0.016)*sin(a),cz+(r+0.016)*cos(a)])
      }
      _skin(rows) _skin([lip,fold])
      def int ink=_ink,part=_part,twin=_twin
      def str group=_parts[_part][0]
      _into(group,TRIM,0.030,0.032,0.037,true)
      _skin([fold,wall]) _skin([wall,deep]) _skin([over,wall])
      _ink=ink _part=part _twin=twin
   }
   for part in range(2) {
      def f64 a=part==0 ? z0 : aft,b=part==0 ? fore : z1
      if a-b<0.004 { continue }
      def int n=int(high(1.0,(a-b)/0.065+0.5))
      mut list rows=[]
      for i in range(n+1) { def f64 z=a+(b-a)*float(i)/float(n) rows=rows.append(_column(z,_along(z,3),true)) }
      _skin(rows)
      ;; Turned under at the sill.
      mut list foot=[],under=[]
      for row in rows { foot=foot.append(row[0]) under=under.append([float(row[0][0])-0.09,float(row[0][1])+0.004,row[0][2]]) }
      _skin([foot,under])
   }
   _cell=keep
}

fn _shut(f64 z,bool forward) {
   ;; The folded edge of a side panel at a shut line.
   def pts=_column(z,_along(z,3),true)
   _return(pts,[-0.055,0.0,0.0],forward)
}

fn _flare(int well,f64 wide,f64 thick) {
   ;; A bolted-on arch trim that follows the opening.
   def cut=_wells[well]
   def f64 keep=_cell,r=float(cut[2]),cz=float(cut[0]),cy=float(cut[1])
   _cell=1.0
   mut list rows=[]
   for i in range(37) {
      def f64 a=3.141592653589793*float(i)/36.0
      mut list row=[]
      for q in [[r+wide,-0.006],[r+wide-0.006,thick*0.72],[r+wide*0.55,thick],[r+0.006,thick*0.94],[r-0.016,thick*0.62],[r-0.018,-0.050]] {
         def f64 p=float(q[0]),z=cz+p*cos(a),y=cy+p*sin(a)
         row=row.append([_skin_x(z,y)+float(q[1]),y,z])
      }
      rows=rows.append(row)
   }
   ;; Only as far down as the body itself goes.
   mut list kept=[]
   for row in rows { if float(row[0][1])>_along(float(row[0][2]),3)+0.004 && float(row[0][2])<2.10 && float(row[0][2])> -2.10 { kept=kept.append(row) } }
   _skin(kept,true)
   for end in [0,kept.len-1] {
      def row=kept[end]
      for k in range(1,row.len-1) { _flat3(row[0],row[k],row[k+1]) _flat3(row[0],row[k+1],row[k]) }
   }
   _cell=keep
}

fn _fascia(f64 end,list profile,f64 bow) {
   ;; The nose or tail: from the centre line round the corner to the sides at
   ;; `end`. The profile gives height and how far the middle stands out. Its
   ;; last column is the wing's own rib, so the corner seam closes; a dark
   ;; copy just inside is what shows from below and through the arches.
   def f64 keep=_cell,way=end>0.0 ? 1.0 : -1.0,top=_along(end,2)
   _cell=1.0
   mut list fine=[]
   ;; Down to the wing's own foot, or the corner shows its hollow inside.
   def f64 foot=_along(end,3),low_=float(profile[0][0])
   if low_-foot>0.004 { fine=fine.append([foot,high(0.004,float(profile[0][1])-0.5*(low_-foot))]) }
   for i in range(profile.len-1) {
      def a=profile[i],b=profile[i+1]
      for k in range(4) { def f64 t=0.25*float(k) fine=fine.append([_line(float(a[0]),float(b[0]),t),_line(float(a[1]),float(b[1]),t)]) }
   }
   fine=fine.append(profile[profile.len-1])
   def int ink=_ink,part=_part,twin=_twin
   def str group=_parts[_part][0]
   for layer in range(2) {
      if layer==1 { _into(group,TRIM,0.030,0.032,0.037,true) }
      def f64 inset=layer==1 ? 0.014 : 0.0
      mut list rows=[],lines=fine
      if layer==1 { lines=profile }
      for i in range(17) {
         def f64 a=1.5707963268*float(i)/16.0,s=i==0 ? 0.0 : _pow(sin(a),bow),c=i==16 ? 0.0 : _pow(cos(a),bow)
         mut list row=[]
         for q in lines {
            def f64 y=float(q[0]),u=low(1.0,high(0.0,(y-top)/ROLL))
            def f64 x=_skin_x(end,low(y,top))-ROLL*(1.0-sqrt(high(0.0,1.0-u*u)))
            row=row.append([high(0.0,x*s-inset),y,end+way*(float(q[1])*c-inset)])
         }
         rows=rows.append(row)
      }
      _skin(rows,layer==0 ? way<0.0 : way>0.0)
      if layer==0 {
         ;; The flat top closes the step between nose and wing.
         mut list rim=[],back=[]
         for row in rows { def q=row[row.len-1] rim=rim.append(q) back=back.append([q[0],q[1],end]) }
         _skin([rim,back],way>0.0)
      }
   }
   _ink=ink _part=part _twin=twin
   _cell=keep
}

;; A lid between the wings: bonnet or rear deck. `crown` raises its middle,
;; `drop` rolls the outer end down over the grille or tail.
fn _lid(str group,f64 z0,f64 z1,f64 crown,f64 lip,bool vee) {
   def f64 keep=_cell,gap=0.006
   _cell=1.0
   _body(group)
   mut list rows=[]
   for i in range(15) {
      def f64 t=float(i)/14.0,z=z0+(z1-z0)*t,half=_inner(z)-gap
      ;; Flatten toward both ends so the edges meet the scuttle and nose.
      def f64 rise=crown*low(1.0,3.2*(t<0.5 ? t : 1.0-t)+0.25)
      mut list row=[]
      for q in [0.0,0.22,0.42,0.50,0.60,0.80,0.94,1.0] {
         def f64 u=float(q),v=vee ? (u<0.42 ? 1.0 : (u<0.60 ? 1.0-(u-0.42)/0.18*0.62 : 0.38*(1.0-(u-0.60)/0.40))) : 1.0-u*u
         row=row.append([half*u,_crest(z)+rise*v+0.004,z])
      }
      rows=rows.append(row)
   }
   _skin(rows,z0>z1)
   mut list side=[]
   for row in rows { side=side.append(row[7]) }
   _return(side,[-0.004,-0.040,0.0],z0<z1)
   _return(rows[0],[0.0,-0.045,z0>z1 ? -0.008 : 0.008],z0<z1)
   _return(rows[14],[0.0,-lip,z0>z1 ? 0.012 : -0.012],z0>z1)
   _cell=keep
}

fn _lid_y(f64 x,f64 z,f64 z0,f64 z1,f64 crown,bool vee) f64 {
   def f64 t=(z-z0)/(z1-z0),u=low(1.0,abs(x)/(_inner(z)-0.006)),rise=crown*low(1.0,3.2*(t<0.5 ? t : 1.0-t)+0.25)
   _crest(z)+rise*(vee ? (u<0.42 ? 1.0 : (u<0.60 ? 1.0-(u-0.42)/0.18*0.62 : 0.38*(1.0-(u-0.60)/0.40))) : 1.0-u*u)+0.004
}

fn _louvres(str group,f64 x,f64 z,f64 w,f64 d,int n,f64 z0,f64 z1,f64 crown,bool vee) {
   ;; A framed vent that lies on a lid, slats leaning into the wind.
   def f64 y=_lid_y(x,z,z0,z1,crown,vee),lean=(_lid_y(x,z-0.5*d,z0,z1,crown,vee)-_lid_y(x,z+0.5*d,z0,z1,crown,vee))/d
   def f64 keep=_cell
   _cell=1.0
   _dark(group)
   _tilted(x,y+0.002,z,w,0.014,d,lean,0.005)
   _into(group,METAL,0.17,0.185,0.20,true)
   for i in range(n) {
      def f64 at=z-0.5*d+d*(float(i)+0.5)/float(n)
      _tilted(x,_lid_y(x,at,z0,z1,crown,vee)+0.012,at,w-0.024,0.006,0.86*d/float(n),lean+0.30,0.002)
   }
   _cell=keep
}

;; A half door cut from the same side, with a capping rail, a card inside,
;; a handle and a kick strip.
fn _halfdoor(list stripe) {
   def f64 keep=_cell,front=0.634,back= -0.564
   _cell=1.0
   _body("door_l")
   mut list rows=[],caps=[],inner=[],feet=[],card=[]
   for i in range(17) {
      def f64 z=front+(back-front)*float(i)/16.0
      def row=_column(z,_along(z,3)+0.028,false)
      def top=row[10]
      rows=rows.append(row)
      caps=caps.append([top,[float(top[0])-0.012,float(top[1])+0.020,z],[float(top[0])-0.046,float(top[1])+0.022,z],[float(top[0])-0.062,float(top[1])-0.006,z]])
      feet=feet.append(row[0]) inner=inner.append([float(row[0][0])-0.050,row[0][1],z])
      card=card.append([[float(top[0])-0.060,float(top[1])-0.004,z],[_skin_x(z,0.12)-0.058,0.12,z],[float(row[0][0])-0.050,row[0][1],z]])
   }
   _skin(rows) _skin([feet,inner])
   for end in [0,16] {
      def row=rows[end]
      _return(row,[-0.055,0.0,0.0],end==0)
   }
   _dark("door_l")
   _skin(caps)
   _into("door_l",CLOTH,0.070,0.074,0.084,true)
   _skin(card)
   ;; Painted band and handle sit on the skin, wherever it bows.
   if stripe.len>0 {
      _into("door_l",TRIM,float(stripe[2]),float(stripe[3]),float(stripe[4]),true)
      mut list a=[],b=[]
      for i in range(17) {
         def f64 z=front-0.012+(back-front+0.024)*float(i)/16.0,y0=float(stripe[0]),y1=float(stripe[1])
         a=a.append([_skin_x(z,y0)+0.0018,y0,z]) b=b.append([_skin_x(z,y1)+0.0018,y1,z])
      }
      _skin([b,a])
   }
   _dark("door_l")
   def f64 hy=_along(-0.41,2)-0.085
   _box(_skin_x(-0.41,hy)+0.004,hy,-0.41,0.026,0.030,0.150,0.009)
   _into("door_l",METAL,0.55,0.58,0.61,true)
   _box(_skin_x(-0.41,hy)+0.013,hy+0.002,-0.41,0.014,0.014,0.118,0.005)
   _cell=keep
}

fn _stripe(str group,f64 z0,f64 z1,list stripe) {
   ;; The door's band carried on over a wing or quarter.
   def f64 keep=_cell
   _cell=1.0
   _into(group,TRIM,float(stripe[2]),float(stripe[3]),float(stripe[4]),true)
   mut list a=[],b=[]
   for i in range(25) {
      def f64 z=z0+(z1-z0)*float(i)/24.0,y0=float(stripe[0]),y1=float(stripe[1])
      a=a.append([_skin_x(z,y0)+0.0035,y0,z]) b=b.append([_skin_x(z,y1)+0.0035,y1,z])
   }
   _skin([b,a])
   _cell=keep
}

fn _sill(f64 drop) {
   ;; Dark rocker below the doors.
   def f64 keep=_cell
   _cell=1.0
   _dark("skirt_l")
   mut list rows=[]
   for i in range(9) {
      def f64 z=0.70-1.33*float(i)/8.0,s=_along(z,3),x=_skin_x(z,s)
      rows=rows.append([[x-0.10,s-drop,z],[x+0.020,s-drop,z],[x+0.044,s-drop+0.022,z],[x+0.042,s-0.014,z],[x+0.014,s+0.018,z],[x-0.10,s+0.022,z]])
   }
   _skin(rows)
   for i in [0,8] { def row=rows[i] for k in range(1,row.len-1) { if i==0 { _flat3(row[0],row[k+1],row[k]) } else { _flat3(row[0],row[k],row[k+1]) } } }
   _cell=keep
}

fn _glazed(bool high_) {
   ;; Windscreen between the A-pillars, its header and scuttle seal. The
   ;; sprint has only a wind deflector.
   def f64 top=high_ ? 0.952 : 0.700,back=high_ ? 0.226 : 0.450,half=high_ ? 0.594 : 0.646
   def f64 base=0.505
   def f64 keep=_cell
   _cell=1.0
   _into("glass_front",GLASS,0.235,0.37,0.40)
   mut list rows=[]
   for i in range(5) {
      def f64 t=float(i)/4.0
      mut list row=[]
      for k in range(9) {
         def f64 u=float(k)/4.0-1.0
         row=row.append([u*_line(0.664,half,t),_line(base,top,t),_line(0.668,back,t)+0.045*(1.0-u*u)*(1.0-0.5*t)])
      }
      rows=rows.append(row)
   }
   _skin(rows)
   _dark("frame",false)
   _bend([[-half,top,back],[-0.5*half,top,back+0.017],[0.5*half,top,back+0.017],[half,top,back]],0.016,8)
   ;; The scuttle closes the gap from the bonnet to the glass and dash.
   mut list sc=[]
   for k in range(9) {
      def f64 u=float(k)/4.0-1.0
      sc=sc.append([[u*0.70,_crest(0.665)-0.012,0.735],[u*0.70,_crest(0.665)-0.006,0.690],[u*0.690,base+0.014,0.672+0.045*(1.0-u*u)],[u*0.690,base-0.050,0.655]])
   }
   _skin(sc)
   _cell=keep
}

fn _doorglass() {
   ;; A closed cab's window, in a slim frame that moves with the door.
   def f64 y=_along(0.0,2)+0.016,x0=_skin_x(0.0,_along(0.0,2))-0.034
   _dark("door_l")
   _hoop([[x0,y,0.585],[0.655,0.935,0.236],[0.655,0.935,-0.545],[x0,y,-0.545]],0.017,8)
   _into("glass_door_l",GLASS,0.22,0.34,0.39,true)
   def f64 keep=_cell
   _cell=0.16
   _quad([x0-0.004,y,0.575],[x0-0.004,y,-0.538],[0.652,0.930,-0.538],[0.652,0.930,0.238])
   _cell=keep
}

fn _canopy(f64 z0,f64 z1,f64 half,f64 y,list ink) {
   ;; One roof skin: bowed, with a rolled edge and a flat lining.
   def f64 keep=_cell
   _cell=1.0
   if _shell==4 { _body("shell",false) } elif ink.len==3 { _into("shell",TRIM,float(ink[0]),float(ink[1]),float(ink[2])) } else { _dark("shell",false) }
   mut list rows=[]
   def int n=12
   for i in range(n+1) {
      def f64 t=float(i)/float(n),z=z0+(z1-z0)*t,e=low(1.0,12.0*low(t,1.0-t)),wide=half-0.030*(1.0-e)*(1.0-e)
      mut list ring=[]
      for k in range(13) {
         def f64 u=float(k)/6.0-1.0
         ring=ring.append([wide*u,y+(0.030+0.026*(1.0-u*u)+(abs(u)>0.99 ? -0.018 : 0.0))*(0.45+0.55*e),z])
      }
      ring=ring.append([wide-0.004,y-0.034,z]).append([-wide+0.004,y-0.034,z]).append(ring[0])
      if i==0 { rows=rows.append(_middle(ring)) }
      rows=rows.append(ring)
      if i==n { rows=rows.append(_middle(ring)) }
   }
   _closed(rows)
   _cell=keep
}

fn _lightbar(f64 y,f64 z) {
   _dark("shell",false)
   _box(0.0,y,z,1.16,0.088,0.085,0.022)
   _dark("shell")
   _box(0.50,y-0.052,z-0.006,0.048,0.050,0.075,0.008)
   for x in [0.096,0.288,0.480] {
      _pane_lamp("shell","roof_light_l",[x,y,z+0.045],[0.0,0.0,1.0],0.166,0.058,[0.84,0.91,1.0],3)
   }
}

fn _arms(f64 y) {
   ;; Mirrors on short arms at the front of the door.
   _dark("mirror_l")
   def f64 x=_skin_x(0.53,_along(0.53,2))
   _tube([x-0.02,_along(0.53,2)+0.012,0.53],[x+0.055,y,0.515],0.011)
   def f64 keep=_cell
   _cell=1.0
   _body("mirror_l")
   _pod([x+0.115,y+0.012,0.505],[0.088,0.0,-0.008],[0.0,0.058,0.0],[0.006,0.0,0.050],0.40)
   _into("mirror_l",METAL,0.72,0.78,0.82,true)
   _pod([x+0.115,y+0.012,0.4845],[0.076,0.0,-0.007],[0.0,0.047,0.0],[0.0,0.0,0.003],1.0)
   _cell=keep
}

fn _tail_unit(str holder,f64 x,f64 y,f64 z,f64 w,f64 h,bool upright) {
   ;; Stop, turn and reverse in one frame, side by side or stacked.
   _dark(holder)
   _box(x,y,z+0.004,w+0.030,h+0.030,0.030,0.009)
   def back=[0.0,0.0,-1.0]
   if upright {
      _pane_lamp(holder,"lamp_tail_l",[x,y+0.20*h,z-0.012],back,w,0.50*h,[0.90,0.03,0.015],4)
      _pane_lamp(holder,"signal_l",[x,y-0.18*h,z-0.012],back,w,0.20*h,[1.0,0.39,0.01],2)
      _pane_lamp(holder,"reverse_l",[x,y-0.40*h,z-0.012],back,w,0.16*h,[0.84,0.87,0.92],2)
   } else {
      _pane_lamp(holder,"lamp_tail_l",[x-0.02*w,y,z-0.012],back,0.50*w,h,[0.90,0.03,0.015],3)
      _pane_lamp(holder,"signal_l",[x+0.375*w,y,z-0.012],back,0.22*w,h,[1.0,0.39,0.01],3)
      _pane_lamp(holder,"reverse_l",[x-0.39*w,y,z-0.012],back,0.18*w,h,[0.84,0.87,0.92],3)
   }
}

fn _eyes(str holder,f64 x,f64 y,f64 z,f64 way) {
   ;; A painted recovery loop.
   _into(holder,METAL,0.86,0.13,0.05,true)
   _hoop([[x-0.045,y,z],[x-0.045,y,z+0.085*way],[x+0.045,y,z+0.085*way],[x+0.045,y,z]],0.013,10)
}

fn _coachwork(int shell) {
   _form(shell)
   _cell=0.25
   if shell==4 { _utility() } elif shell==5 { _hopper() } elif shell==6 { _sprint() } else { _raider() }
   _lines=[] _wells=[]
}

;; Short utility wagon with painted arch extensions, recessed lamp
;; panels, alpine windows and an externally mounted spare.
fn _marker(str holder,str lens,f64 x,f64 y,f64 z,f64 r,list tint) {
   def list p=[x,y,z],n=[0.0,0.0,z>0.0 ? 1.0 : -1.0]
   _spot(lens,p,n,r,holder)
   _dark(holder)
   _lathe(p,n,[[-0.012,0.0],[-0.012,r*1.22],[0.012,r*1.22],[0.012,0.0]],16)
   _into(lens,LAMP,float(tint[0]),float(tint[1]),float(tint[2]),true)
   _lathe(p,n,[[0.011,r],[0.026,r*0.90],[0.030,0.0]],16)
}

fn _utility() {
   def list band=[0.355,0.374,0.30,0.46,0.413]
   _body("fender_l") _flankside(2.00,0.650,0) _shut(0.650,false)
   _stripe("fender_l",0.885,0.655,band)
   _body("fender_l") _flare(0,0.105,0.094)
   _halfdoor(band) _doorglass() _arms(0.600)
   _body("boot") _flankside(-0.580,-2.02,1) _shut(-0.580,true)
   _stripe("boot",-0.585,-1.035,band)
   _body("boot") _flare(1,0.105,0.094)
   _sill(0.075)
   ;; A step on two brackets, clear of the rocker.
   _dark("skirt_l")
   _box(0.945,-0.345,-0.02,0.150,0.030,1.10,0.010)
   for z in [-0.45,0.40] { _tube([0.80,-0.300,z],[0.93,-0.345,z],0.016) }
   _into("skirt_l",METAL,0.45,0.487,0.514,true)
   for k in range(3) { _box(0.905+0.040*float(k),-0.328,-0.02,0.012,0.006,1.04,0.002) }
   _lid("bonnet",0.735,2.055,0.086,0.105,true)
   _body("door_l")
   for y in [0.018,0.323] {
      def f64 x=_skin_x(0.555,y)
      _box(x+0.009,y,0.566,0.032,0.051,0.115,0.007)
      _tube([x+0.024,y-0.034,0.605],[x+0.024,y+0.034,0.605],0.010)
   }
   for z in [1.02,1.62] { _dark("bonnet") _box(_inner(z)-0.012,_crest(z)+0.014,z,0.030,0.022,0.085,0.006) }
   ;; Snorkel up the right-hand pillar.
   _dark("shell",false)
   _bend([[-0.905,0.42,0.86],[-0.905,0.60,0.80],[-0.840,0.86,0.545],[-0.775,1.09,0.350]],0.030,12)
   _box(-0.775,1.125,0.350,0.085,0.090,0.120,0.022)
   _box(-0.865,0.415,0.90,0.111,0.118,0.194,0.014)
   _box(-0.775,1.123,0.415,0.073,0.065,0.014,0.005)
   _into("shell",METAL,0.33,0.36,0.37)
   for y in [1.102,1.123,1.144] { _box(-0.775,y,0.424,0.066,0.006,0.010,0.002) }
   _tube([-0.840,0.86,0.545],[-0.691,0.86,0.453],0.013,10)
   _dark("boot")
   _box(0.712,0.753,-1.305,0.035,0.442,0.029,0.005)
   _box(0.733,0.530,-1.265,0.042,0.028,1.31,0.006)
   _body("boot")
   _box(0.696,0.972,-1.289,0.075,0.034,1.446,0.008)
   ;; Face.
   _body("bumper_f")
   _fascia(2.00,[[-0.060,0.055],[0.020,0.066],[0.300,0.070],[0.470,0.066],[0.500,0.058],[0.545,0.030]],0.42)
   _dark("bumper_f",false)
   _box(0.0,0.207,2.073,0.802,0.545,0.056,0.025)
   _into("bumper_f",METAL,0.205,0.233,0.245)
   for k in range(10) { _box(0.0,0.006+float(k)*0.047,2.105,0.757,0.015,0.017,0.003) }
   _dark("bumper_f")
   _box(0.596,0.252,2.057,0.368,0.378,0.046,0.028)
   _lamp("bumper_f","lamp_head_l",0.536,0.253,2.089,0.114)
   _marker("bumper_f","signal_l",0.707,0.339,2.086,0.041,[1.0,0.41,0.04])
   _marker("bumper_f","lamp_fog_l",0.707,0.162,2.086,0.041,[0.91,0.94,0.98])
   _dark("bumper_f",false)
   _box(0.0,-0.078,2.112,1.825,0.145,0.164,0.018)
   _into("bumper_f",METAL,0.465,0.488,0.493)
   _tilted(0.0,-0.152,2.038,0.649,0.039,0.282,-0.47,0.008)
   _eyes("bumper_f",0.340,-0.125,2.142,1.0)
   _glazed(true)
   ;; Load bay: pillars, one long roof, glass between.
   _body("boot")
   for q in [[-0.636,0.154],[-1.916,0.184]] {
      def f64 z=float(q[0]),x=_skin_x(z,_along(z,2))
      _block([0.5*(x-0.030+0.690),0.735,z],[0.026,0.0,0.0],[0.5*(0.690-x+0.030),0.235,0.0],[0.0,0.0,0.5*float(q[1])],0.010)
   }
   _dark("boot",false)
   _box(0.0,0.505,-1.30,1.500,0.020,1.340,0.004)
   def f64 wx=_skin_x(-1.3,0.49)-0.036
   _into("glass_quarter_l",GLASS,0.22,0.35,0.39,true)
   _quad([wx,0.530,-0.630],[wx,0.530,-1.915],[0.690,0.962,-1.915],[0.690,0.962,-0.630])
   _into("glass_rear",GLASS,0.22,0.35,0.39)
   _quad([-0.735,0.530,-2.028],[-0.655,0.955,-1.975],[0.655,0.955,-1.975],[0.735,0.530,-2.028])
   ;; The upper quarter lights sit in the rolled shoulder of the roof.
   _body("boot")
   _box(0.682,0.951,-1.296,0.070,0.068,1.438,0.013)
   _box(0.665,1.036,-1.294,0.090,0.135,1.438,0.018)
   _dark("boot")
   _box(0.712,1.033,-1.300,0.024,0.092,1.054,0.011)
   _into("glass_quarter_l",GLASS,0.29,0.41,0.444,true)
   _box(0.725,1.033,-1.300,0.008,0.064,1.006,0.003)
   _body("shell")
   _box(0.675,1.026,-0.134,0.084,0.144,0.905,0.020)
   _body("shell",false)
   _box(0.0,1.023,0.243,1.365,0.147,0.118,0.018)
   _box(0.0,1.025,-1.975,1.382,0.143,0.105,0.018)
   _canopy(0.330,-2.045,0.72,1.074,[])
   _body("shell")
   for x in [0.125,0.352,0.554] {
      _box(x,1.132-0.054*float(x)*float(x),-1.10,0.044,0.018,1.51,0.006)
   }
   _dark("boot")
   _box(0.543,0.745,-2.008,0.022,0.45,0.027,0.007)
   ;; Tailgate, upright lamps, plate and spare on the back door.
   _body("bumper_r")
   _fascia(-2.02,[[-0.120,0.035],[-0.060,0.050],[0.300,0.052],[0.460,0.048],[0.490,0.040],[0.535,0.014]],0.36)
   _dark("bumper_r",false)
   _box(0.0,-0.135,-2.120,1.600,0.130,0.150,0.032)
   _dark("bumper_r")
   _box(0.585,0.180,-2.074,0.006,0.560,0.008,0.002)
   _marker("bumper_r","lamp_tail_l",0.705,0.274,-2.073,0.055,[0.87,0.028,0.015])
   _marker("bumper_r","signal_l",0.705,0.092,-2.073,0.044,[1.0,0.36,0.016])
   _marker("bumper_r","reverse_l",0.580,0.092,-2.073,0.038,[0.93,0.95,1.0])
   _body("bumper_r",false)
   for y in [0.202,0.429] { _box(0.50,y,-2.084,0.147,0.055,0.056,0.009) }
   _dark("bumper_r",false)
   _box(-0.49,0.394,-2.087,0.126,0.035,0.038,0.009)
   _eyes("bumper_r",0.400,-0.140,-2.180,-1.0)
   def list hub=[-0.029,0.362,-2.082],out=[0.0,0.0,-1.0]
   _into("bumper_r",RUBBER,0.038,0.040,0.045)
   _lathe(hub,out,[[0.0,0.190],[0.0,0.300],[0.030,0.352],[0.170,0.352],[0.198,0.310],[0.198,0.215],[0.150,0.205]],36)
   for i in range(36) {
      def f64 a=6.283185307*float(i)/36.0,c=cos(a),s=sin(a)
      _block([-0.029+0.350*c,0.362+0.350*s,-2.18],[0.012*c,0.012*s,0.0],[-0.024*s,0.024*c,0.0],[0.0,0.0,0.067],0.005)
   }
   _into("bumper_r",ALLOY,0.67,0.69,0.695)
   _lathe(hub,out,[[0.150,0.207],[0.150,0.090],[0.176,0.074],[0.176,0.0]],30)
   _dark("bumper_r",false)
   for i in range(6) { def f64 a=1.0471976*float(i) _tube([-0.029+0.140*cos(a),0.362+0.140*sin(a),-2.228],[-0.029+0.140*cos(a),0.362+0.140*sin(a),-2.236],0.026,12) }
   _number([0.0,-0.135,-2.198],0.0)
}

;; Monster pickup: a square-shouldered cab and open bed that ride above the
;; tyres, with a barred grille, stacked square lamps and a lit roll bar.
fn _hopper() {
   def list flash=[0.075,0.125,0.055,0.058,0.066]
   _body("fender_l") _flankside(2.08,0.650,0) _shut(0.650,false)
   _dark("fender_l") _flare(0,0.050,0.034)
   _halfdoor(flash) _arms(0.590)
   _body("door_l") _hoop([[0.790,0.500,0.560],[0.655,0.935,0.236],[0.655,0.935,-0.500],[0.790,0.498,-0.520]],0.020,10)
   _body("boot") _flankside(-0.580,-2.08,1) _shut(-0.580,true)
   _dark("boot") _flare(1,0.050,0.034)
   _sill(0.095)
   _dark("skirt_l")
   _hoop([[0.80,-0.300,0.560],[0.965,-0.375,0.440],[0.965,-0.375,-0.480],[0.80,-0.300,-0.600]],0.030,12)
   _lid("bonnet",0.735,2.135,0.062,0.085,true)
   _louvres("bonnet",0.180,1.08,0.200,0.300,5,0.735,2.135,0.062,true)
   ;; A blower scoop through the middle, three butterflies in its mouth.
   _dark("bonnet",false)
   _box(0.0,_crest(1.46)+0.075,1.460,0.330,0.080,0.330,0.020)
   _into("bonnet",METAL,0.66,0.69,0.72)
   _tilted(0.0,_crest(1.46)+0.160,1.470,0.360,0.110,0.300,-0.10,0.030)
   _dark("bonnet",false)
   _tilted(0.0,_crest(1.46)+0.172,1.622,0.312,0.066,0.010,-0.10,0.004)
   _into("bonnet",METAL,0.78,0.14,0.06)
   for x in [-0.100,0.0,0.100] { _lathe([x,_crest(1.46)+0.172,1.628],[0.0,0.08,1.0],[[0.0,0.028],[0.006,0.026],[0.008,0.0]],16) }
   ;; Face.
   _body("bumper_f")
   _fascia(2.08,[[0.070,0.020],[0.120,0.060],[0.420,0.072],[0.530,0.064],[0.560,0.054],[0.605,0.028]],0.34)
   _dark("bumper_f",false)
   _box(0.0,0.330,2.152,1.520,0.330,0.034,0.040)
   _into("bumper_f",METAL,0.66,0.69,0.72)
   for k in range(4) { _box(0.0,0.222+0.072*float(k),2.174,0.800,0.026,0.026,0.008) }
   _box(0.0,0.330,2.180,0.040,0.290,0.030,0.008)
   for y in [0.258,0.400] {
      _pane_lamp("bumper_f",y>0.3 ? "lamp_head_l" : "lamp_fog_l",[0.575,y,2.172],[0.0,0.0,1.0],0.250,0.108,[0.92,0.95,1.0],2)
   }
   _pane_lamp("bumper_f","signal_l",[0.735,0.330,2.172],[0.0,0.0,1.0],0.046,0.250,[1.0,0.31,0.012],4)
   ;; Tube bumper and a skid plate that sweeps back under the frame.
   _dark("bumper_f",false)
   _hoop([[-0.58,0.10,1.97],[-0.66,0.055,2.180],[-0.56,0.045,2.235],[0.56,0.045,2.235],[0.66,0.055,2.180],[0.58,0.10,1.97]],0.046,14)
   _hoop([[-0.40,0.045,2.225],[-0.34,-0.140,2.130],[0.34,-0.140,2.130],[0.40,0.045,2.225]],0.032,12)
   _into("bumper_f",METAL,0.42,0.45,0.48)
   _tilted(0.0,-0.105,1.985,0.80,0.022,0.40,-0.52,0.008)
   _dark("bumper_f")
   for k in range(3) { _tilted(0.070+0.115*float(k),-0.092,1.985,0.050,0.016,0.240,-0.52,0.006) }
   _eyes("bumper_f",0.250,0.030,2.265,1.0)
   _glazed(true)
   _canopy(0.300,-0.640,0.690,0.985,[])
   _lightbar(1.090,0.215)
   ;; Bed: walls folded in round the engine, floor, roll bar.
   _body("boot")
   mut list lip=[],down=[]
   for i in range(15) { def f64 z= -0.580-1.50*float(i)/14.0 lip=lip.append([_inner(z),_crest(z),z]) down=down.append([_inner(z)-0.012,0.330,z]) }
   _skin([down,lip])
   _dark("boot",false)
   _box(0.0,0.480,-0.655,1.26,0.29,0.030,0.008)
   _body("wing")
   _hoop([[0.560,0.300,-0.900],[0.575,1.010,-0.830],[0.490,1.075,-0.822],[0.0,1.075,-0.822]],0.036,14)
   _tube([0.570,0.985,-0.832],[0.590,0.560,-1.780],0.030,12)
   _dark("wing")
   for x in [0.165,0.395] { _lamp("wing","roof_light_l",x,1.165,-0.790,0.066) _tube([x,1.075,-0.822],[x,1.110,-0.815],0.014) }
   ;; Tailgate.
   _body("bumper_r")
   _fascia(-2.08,[[0.060,0.020],[0.110,0.045],[0.420,0.052],[0.540,0.048],[0.565,0.040],[0.605,0.016]],0.30)
   _return([[0.0,0.605,-2.096],[0.30,0.605,-2.096],[0.640,0.605,-2.094]],[0.0,-0.004,0.050])
   _dark("bumper_r",false)
   _box(0.0,0.420,-2.052,1.300,0.350,0.030,0.010)
   _box(0.0,0.345,-2.136,0.820,0.200,0.014,0.006)
   _body("bumper_r",false)
   _box(0.0,0.345,-2.144,0.760,0.150,0.012,0.005)
   _dark("bumper_r",false)
   _box(0.0,0.505,-2.140,0.220,0.034,0.024,0.009)
   _tail_unit("bumper_r",0.620,0.335,-2.134,0.150,0.340,true)
   _dark("bumper_r",false)
   _hoop([[-0.58,0.10,-1.95],[-0.60,0.010,-2.150],[-0.50,0.0,-2.185],[0.50,0.0,-2.185],[0.60,0.010,-2.150],[0.58,0.10,-1.95]],0.042,14)
   _number([0.0,0.140,-2.142],0.0)
   ;; The high stop lamp hangs under the roll bar.
   _pane_lamp("wing","wing_stop_l",[0.225,1.075,-0.862],[0.0,0.0,-1.0],0.330,0.030,[0.91,0.036,0.014],2)
}

;; Track car: a low wedge with slit lamps, deep intake and splitter, a
;; louvred engine deck, and a plank wing over the diffuser.
fn _sprint() {
   def list flash=[-0.166,-0.080,0.97,0.76,0.085]
   ;; Open wheel body. Front planes and the side pods detach independently.
   _halfdoor(flash) _arms(0.490) _sill(0.050)
   _body("bonnet",false)
   _fairing([[0.55,0.102,0.701,0.343],[0.83,0.091,0.414,0.284],[1.44,0.026,0.252,0.211],[1.98,-0.063,0.158,0.111],[2.16,-0.109,0.136,0.054],[2.19,-0.115,0.0,0.0]])
   _into("bonnet",TRIM,0.97,0.97,0.99,false)
   _tilted(0.0,0.210,1.43,0.256,0.018,1.418,0.306,0.007)
   _into("bonnet",TRIM,0.99,0.74,0.035,true)
   _tilted(0.138,0.210,1.43,0.019,0.016,1.418,0.306,0.004)
   _dark("bumper_f",false)
   _box(0.0,-0.208,1.966,1.906,0.035,0.399,0.012)
   _body("bumper_f")
   _tilted(0.942,-0.135,1.972,0.026,0.193,0.451,0.08,0.009)
   _into("bumper_f",TRIM,0.98,0.98,0.99,true)
   _tilted(0.57,-0.152,1.902,0.716,0.027,0.235,0.24,0.007)
   _into("bumper_f",TRIM,0.99,0.74,0.035,true)
   _tilted(0.57,-0.099,1.792,0.716,0.022,0.088,0.41,0.006)
   _body("fender_l")
   _box(0.764,0.01,0.061,0.325,0.412,1.351,0.046)
   _dark("fender_l")
   _box(0.77,0.015,0.739,0.257,0.282,0.018,0.008)
   _into("fender_l",METAL,0.23,0.25,0.29,true)
   for i in range(7) { _box(0.77,-0.092+float(i)*0.035,0.751,0.229,0.009,0.016,0.003) }
   _into("fender_l",TRIM,0.99,0.74,0.035,true)
   _box(0.928,0.127,0.060,0.008,0.050,1.238,0.003)
   _pane_lamp("fender_l","lamp_head_l",[0.768,0.184,0.735],[0.0,0.0,1.0],0.229,0.034,[0.84,0.94,1.0],1)
   _glazed(false)
   _body("boot",false)
   _fairing([[-0.535,0.13,0.714,0.36],[-0.77,0.14,0.651,0.394],[-1.44,0.125,0.56,0.359],[-1.91,0.116,0.493,0.274],[-2.00,0.102,0.42,0.207]])
   _into("boot",TRIM,0.95,0.96,0.99,false)
   _fairing([[-0.585,0.436,0.327,0.235],[-0.802,0.479,0.308,0.203],[-1.71,0.377,0.188,0.061]])
   _dark("boot")
   for k in range(6) { _tilted(0.394,0.434-0.007*float(k),-0.817-0.090*float(k),0.211,0.018,0.052,-0.16,0.004) }
   _dark("bumper_r",false)
   _box(0.0,0.097,-1.993,0.888,0.41,0.104,0.026)
   _pane_lamp("bumper_r","lamp_tail_l",[0.276,0.201,-2.047],[0.0,0.0,-1.0],0.237,0.056,[0.90,0.03,0.015],1)
   _dark("bumper_r")
   for x in [0.109,0.355,0.549] { _tilted(x,-0.125,-1.876,0.019,0.121,0.366,0.19,0.005) }
   _dark("wing")
   _block([0.440,0.665,-1.800],[0.011,0.0,0.0],[0.0,0.185,-0.050],[0.0,0.0,0.090],0.004)
   _body("wing")
   _tilted(0.880,0.860,-1.860,0.016,0.215,0.440,0.10,0.006)
   _into("wing",TRIM,0.99,0.74,0.035,true)
   _tilted(0.89,0.918,-1.86,0.006,0.052,0.416,0.10,0.002)
   for w in [[0.852,-1.800,0.300,0.026,0.11],[0.905,-1.985,0.150,0.018,0.34]] {
      if float(w[0])>0.88 { _into("wing",TRIM,0.94,0.95,0.97) } else { _dark("wing",false) }
      def f64 y=float(w[0]),z=float(w[1]),c=float(w[2]),h=float(w[3]),t=float(w[4])
      mut list rows=[]
      for x in [-0.875,-0.44,0.0,0.44,0.875] {
         mut list row=[]
         for q in [[0.5,0.0],[0.47,0.45],[0.28,0.9],[0.0,0.80],[-0.30,0.45],[-0.5,0.06],[-0.5,-0.06],[-0.20,-0.35],[0.15,-0.62],[0.44,-0.40],[0.5,0.0]] {
            def f64 u=float(q[0])*c,v=float(q[1])*h
            row=row.append([float(x),y+v-u*sin(t),z+u*cos(t)+v*sin(t)])
         }
         rows=rows.append(row)
      }
      _closed(rows)
   }
}

;; Desert racer: high rounded wings, quad lamps in a black band, skid plate
;; and roof bar; the tail is an open rack with the spare and sand ladders.
fn _raider() {
   def list flash=[-0.105,-0.055,0.93,0.80,0.50]
   _body("fender_l") _flankside(1.96,0.650,0) _shut(0.650,false)
   _stripe("fender_l",0.815,0.655,flash)
   _dark("fender_l") _flare(0,0.042,0.020)
   _halfdoor(flash) _arms(0.520)
   _body("boot") _flankside(-0.580,-2.02,1) _shut(-0.580,true)
   _stripe("boot",-0.585,-0.860,flash)
   _dark("boot") _flare(1,0.042,0.020)
   _sill(0.060)
   _dark("skirt_l")
   _tube([0.850,-0.300,0.600],[0.850,-0.300,-0.560],0.030,12)
   _lid("bonnet",0.735,2.030,0.050,0.060,false)
   _louvres("bonnet",0.300,1.080,0.190,0.260,5,0.735,2.030,0.050,false)
   ;; Raised centre pressing, external hinges and latches.
   _body("bonnet",false)
   _tilted(0.0,0.507,1.333,0.67,0.084,1.08,-0.037,0.039)
   _dark("bonnet")
   _box(0.364,0.54,0.846,0.075,0.035,0.147,0.009)
   _box(0.438,0.412,1.988,0.041,0.105,0.056,0.009)
   ;; Face.
   _body("bumper_f")
   _fascia(1.96,[[-0.010,0.050],[0.040,0.082],[0.240,0.094],[0.345,0.084],[0.380,0.070],[0.420,0.044]],0.44)
   _dark("bumper_f",false)
   _box(0.0,0.227,2.050,0.826,0.318,0.030,0.012)
   _dark("bumper_f")
   _box(0.582,0.23,2.052,0.298,0.308,0.042,0.015)
   _into("bumper_f",METAL,0.28,0.31,0.34)
   for k in range(7) { _box(0.0,0.104+0.040*float(k),2.068,0.762,0.012,0.018,0.004) }
   _lamp("bumper_f","lamp_head_l",0.582,0.23,2.077,0.119)
   _lamp("bumper_f","lamp_fog_l",0.298,0.008,2.141,0.065)
   _pane_lamp("bumper_f","signal_l",[0.725,0.226,2.022],[0.45,0.0,0.90],0.050,0.120,[1.0,0.34,0.015],3)
   _dark("bumper_f",false)
   _hoop([[-0.57,0.02,1.93],[-0.62,-0.030,2.100],[-0.52,-0.040,2.145],[0.52,-0.040,2.145],[0.62,-0.030,2.100],[0.57,0.02,1.93]],0.036,14)
   _into("bumper_f",METAL,0.44,0.47,0.50)
   _tilted(0.0,-0.150,1.955,0.880,0.022,0.400,-0.55,0.008)
   _dark("bumper_f")
   for k in range(3) { _tilted(0.075+0.125*float(k),-0.137,1.955,0.055,0.016,0.250,-0.55,0.006) }
   _eyes("bumper_f",0.270,-0.045,2.165,1.0)
   _glazed(true)
   _canopy(0.320,-0.662,0.709,0.985,[0.90,0.86,0.734])
   ;; Gutter rails and recessed roof basket, clear of the spare.
   _dark("shell")
   for z in [0.09,-0.54] {
      _box(0.605,1.059,z,0.055,0.105,0.055,0.009)
   }
   _tube([0.61,1.119,0.123],[0.61,1.119,-0.573],0.016)
   _dark("shell",false)
   for z in [0.104,-0.124,-0.352,-0.56] { _tube([-0.61,1.09,z],[0.61,1.09,z],0.015) }
   _dark("shell")
   _tube([0.61,1.179,0.123],[0.61,1.179,-0.573],0.012)
   for z in [0.123,-0.223,-0.573] { _tube([0.61,1.09,z],[0.61,1.179,z],0.012) }
   _dark("shell",false)
   for z in [0.123,-0.573] { _tube([-0.61,1.179,z],[0.61,1.179,z],0.012) }
   ;; Single intake runs up the passenger pillar.
   _hoop([[-0.77,0.41,0.743],[-0.766,0.591,0.715],[-0.696,0.995,0.316],[-0.696,1.125,0.316]],0.043,12)
   _tilted(-0.696,1.127,0.341,0.129,0.10,0.156,-0.15,0.024)
   _into("shell",METAL,0.36,0.38,0.394)
   for y in [1.097,1.117,1.137] { _box(-0.696,y,0.42,0.10,0.006,0.012,0.002) }
   _lightbar(1.090,0.215)
   ;; Tail: wells folded in, then the rack on its stays.
   _body("boot")
   mut list lip=[],down=[]
   for i in range(15) { def f64 z= -0.580-1.44*float(i)/14.0 lip=lip.append([_inner(z),_crest(z),z]) down=down.append([_inner(z)-0.012,0.250,z]) }
   _skin([down,lip])
   _dark("boot",false)
   _box(0.0,0.420,-0.655,1.24,0.28,0.030,0.008)
   _dark("boot")
   _tube([0.585,0.940,-0.610],[0.600,0.505,-1.880],0.030,12)
   _tube([0.592,0.720,-1.250],[0.600,0.470,-1.250],0.022,10)
   _dark("boot",false)
   for z in [-1.120,-1.560] { _tube([0.595,0.940-0.342*(-0.610-z),z],[-0.595,0.940-0.342*(-0.610-z),z],0.024,12) }
   ;; The spare leans on the two crossbars, strapped at the hub.
   def list hub=[0.0,0.716,-1.345],axis=[0.0,0.9462,-0.3236]
   _into("boot",RUBBER,0.038,0.040,0.045)
   _lathe(hub,axis,[[0.020,0.190],[0.020,0.290],[0.048,0.345],[0.205,0.345],[0.232,0.300],[0.232,0.205],[0.180,0.198]],36)
   _into("boot",ALLOY,0.55,0.58,0.61)
   _lathe(hub,axis,[[0.180,0.200],[0.180,0.090],[0.206,0.074],[0.206,0.0]],30)
   ;; Sand ladders lie along the wing tops, on two pads each.
   _dark("boot")
   for z in [-1.060,-1.640] { _box(0.780,_crest(z)+0.014,z,0.210,0.028,0.050,0.006) }
   _into("boot",TRIM,0.93,0.46,0.065,true)
   for x in [0.685,0.875] { _box(x,0.556,-1.350,0.022,0.032,1.020,0.006) }
   for k in range(9) { _box(0.780,0.556,-1.790+0.110*float(k),0.180,0.022,0.030,0.005) }
   ;; Tail panel.
   _body("bumper_r")
   _fascia(-2.02,[[-0.010,0.020],[0.040,0.042],[0.300,0.048],[0.415,0.042],[0.440,0.034],[0.485,0.014]],0.36)
   _return([[0.0,0.485,-2.034],[0.30,0.485,-2.034],[0.640,0.485,-2.032]],[0.0,-0.004,0.050])
   _dark("bumper_r",false)
   _box(0.0,0.340,-1.992,1.280,0.270,0.030,0.010)
   _box(0.0,0.245,-2.068,1.420,0.176,0.022,0.012)
   _tail_unit("bumper_r",0.545,0.245,-2.080,0.300,0.100,false)
   _number([0.0,0.245,-2.084],0.0)
   _dark("bumper_r",false)
   _hoop([[-0.55,0.03,-1.93],[-0.58,-0.030,-2.090],[-0.48,-0.040,-2.120],[0.48,-0.040,-2.120],[0.58,-0.030,-2.090],[0.55,0.03,-1.93]],0.034,14)
   _eyes("bumper_r",0.300,-0.045,-2.135,-1.0)
   _into("flap_l",RUBBER,0.028,0.028,0.031,true)
   _box(0.960,-0.300,0.790,0.250,0.190,0.012,0.003)
   _box(0.960,-0.235,-1.875,0.240,0.320,0.012,0.003)
}

fn _running_gear() {
   ;; Unit-length assemblies oriented from the chassis to each moving hub.
   _cell=9.0
   _into("link",METAL,0.29,0.32,0.34)
   def origin=[0.0,0.0,0.0],axis=[0.0,0.0,1.0]
   _lathe(origin,axis,[[0.0,0.0],[0.0,0.047],[0.09,0.047],[0.14,0.030],[0.86,0.030],[0.91,0.047],[1.0,0.047],[1.0,0.0]],10)
   _into("shock",METAL,0.73,0.77,0.81)
   _lathe([0.0,0.0,0.0],[0.0,0.0,1.0],[[0.0,0.056],[0.62,0.056],[0.63,0.028],[1.0,0.028]],12)
   _into("shock",METAL,0.19,0.21,0.24)
   for z in [0.05,0.88] {
      _lathe([0.0,0.0,z],axis,[[-0.025,0.026],[-0.02,0.088],[0.02,0.088],[0.025,0.026]],12)
   }
   _into("shock",PAINT,1.0,0.55,0.03)
   mut list coil=[]
   for i in range(65) {
      def f64 a=float(i)*0.7853981634
      coil=coil.append([0.076*cos(a),0.076*sin(a),0.07+0.0125*float(i)])
   }
   _pipe(coil,0.012,6)
   _into("drive",METAL,0.23,0.255,0.27)
   _lathe([0.0,0.0,0.0],[0.0,0.0,1.0],[[0.0,0.11],[0.09,0.11],[0.14,0.055],[0.88,0.055],[0.92,0.092],[1.0,0.092]],12)
   ;; Bellows and metal clamps ride the same shaft as the driven hub.
   _into("drive",RUBBER,0.052,0.057,0.065)
   for end in [0.147,0.724] {
      for i in range(4) {
         def f64 z=float(end)+float(i)*0.032
         def f64 r=0.081-0.005*float(float(end)<0.5 ? i : 3-i)
         _lathe(origin,axis,[[z,0.054],[z+0.013,r],[z+0.020,r],[z+0.032,0.054]],10)
      }
   }
   _into("drive",METAL,0.56,0.583,0.61)
   for z in [0.138,0.278,0.715,0.857] { _lathe(origin,axis,[[z,0.054],[z,0.060],[float(z)+0.011,0.060],[float(z)+0.011,0.054]],10) }
   _into("diff",METAL,0.11,0.135,0.15)
   _lathe([0.0,0.0,0.0],[0.0,0.0,1.0],[[0.0,0.09],[0.22,0.17],[0.76,0.17],[0.91,0.125],[0.93,0.0]],12)
   _into("diff",METAL,0.48,0.50,0.51)
   for i in range(10) {
      def f64 a=0.62831853*float(i)
      _tube([0.135*sin(a),0.135*cos(a),0.79],[0.135*sin(a),0.135*cos(a),0.91],0.013,6)
   }
}

fn _pit_wheel(int style) {
   ;; Parked cars keep their tyre silhouette, tread and spokes, but do not
   ;; need a puncture mesh, rotating hardware or engraved lettering.
   _drop=0.0 _cell=9.0
   def list set=WHEELS()[style<0 || style>=WHEELS().len ? 0 : style]
   def bool road=set[3]=="tyre_road"
   def axis=[1.0,0.0,0.0],p=[0.0,0.0,0.0]
   _into(to_str(set[3]),RUBBER,0.033,0.036,0.043)
   def f64 r=road ? 0.345 : 0.33
   _lathe(p,axis,[[-0.108,0.219],[-0.136,0.263],[-0.126,0.312],[-0.106,r],[0.106,r],[0.126,0.312],[0.136,0.263],[0.108,0.219]],32)
   if !road {
      for i in range(24) {
         def f64 a=6.283185307*float(i)/24.0
         _tilted(0.0,0.334*cos(a),0.334*sin(a),0.236,0.022,0.045,a,0.0)
      }
   }
   _into(to_str(set[2]),METAL,0.145,0.15,0.165)
   _lathe(p,axis,[[-0.107,0.0],[-0.107,0.225],[0.121,0.225],[0.121,0.205],[0.02,0.198],[0.02,0.0]],28)
   _lite=true
   _rim_face(style)
   _lite=false
}

;; Fewer sides and no small hardware, for the wheels of parked cars.
mut bool _lite=false

;; One spoke lofted through `run`: radius, half width, height of the face and
;; how far round it has swept there. The edges are cut back by `edge`.
fn _arm(f64 a,list run,f64 depth,f64 edge) {
   mut list rows=[],back=[]
   for i in range(run.len) {
      if _lite && i%2==1 && i<run.len-1 { continue }
      def q=run[i]
      def f64 r=float(q[0]),h=float(q[1]),x=float(q[2]),t=a+float(q[3]),ca=cos(t),sa=sin(t)
      mut list row=[]
      for e in [[-1.0,-depth],[-1.0,-edge],[-1.0+edge/h*0.9,0.0],[1.0-edge/h*0.9,0.0],[1.0,-edge],[1.0,-depth]] {
         ;; Ends follow the barrel's circle, so nothing pokes through it.
         def f64 w=h*float(e[0]),along=sqrt(high(1e-6,r*r-w*w))
         row=row.append([x+float(e[1]),along*ca-w*sa,along*sa+w*ca])
      }
      rows=rows.append(row) back=back.append([row[5],row[0]])
   }
   _skin(rows) _skin(back)
}

fn _ring(list profile,int sides) { _lathe([0.0,0.0,0.0],[1.0,0.0,0.0],profile,_lite ? 24 : sides) }

fn _studs(int n,f64 r,f64 x,f64 size,f64 tall,f64 turn=0.0) {
   if _lite { return }
   for i in range(n) {
      def f64 a=6.283185307179586*(float(i)+turn)/float(n)
      _lathe([0.0,r*cos(a),r*sin(a)],[1.0,0.0,0.0],[[x-0.012,size],[x+tall*0.7,size],[x+tall,size*0.7],[x+tall,0.0]],6)
   }
}

fn _barrel(str g,f64 lip) {
   ;; The well the tyre sits on, a step inside the lip and the back cover.
   if _lite { return }
   _into(g,ALLOY,0.64,0.67,0.70,false)
   _ring([[-0.108,0.206],[-0.112,0.214],[-0.114,0.226],[-0.104,0.229]],56)
   _ring([[0.100,0.229],[0.118,0.230],[0.123,0.226],[0.123,0.220],[0.116,0.214],[lip+0.004,0.211],[lip,0.206],[lip-0.006,0.202]],56)
   ;; Darker inside, so the spokes stand out from the well behind them.
   _into(g,METAL,0.17,0.18,0.20,false)
   _ring([[lip-0.006,0.202],[0.040,0.198],[-0.108,0.206]],56)
   _into(g,METAL,0.80,0.82,0.84,false)
   _ring([[0.1236,0.2264],[0.1246,0.2235],[0.1240,0.2195],[0.1174,0.2136]],56)
   _tube([0.092,0.196,0.0],[0.112,0.187,0.0],0.0032,8)
   _into(g,TRIM,0.06,0.06,0.065,false)
   _ring([[0.001,0.0],[0.001,0.092],[0.015,0.070],[0.030,0.050],[0.030,0.0]],20)
}

fn _centre(str g,f64 x,f64 wide,int nuts) {
   ;; The hub pad with its nuts in a recess round the cap.
   _into(g,ALLOY,0.64,0.67,0.70,false)
   _ring([[0.018,wide],[x-0.005,wide],[x,wide-0.004],[x-0.001,wide-0.009],[x-0.010,wide-0.013],[x-0.012,wide-0.020],[x-0.012,0.0]],32)
   _into(g,METAL,0.80,0.82,0.84,false)
   _studs(nuts,0.60*wide,x-0.010,0.0090,0.012,0.5)
   _into(g,TRIM,0.07,0.075,0.085,false)
   _ring([[x-0.014,0.022],[x,0.022],[x+0.005,0.017],[x+0.007,0.0]],20)
}

fn _rim_face(int style) {
   "The part of a wheel you look at: spokes, hub pad and hardware."
   def str g=to_str(WHEELS()[style][2])
   if style==0 {
      ;; Six pairs of bars that lean together at the hub, behind the ring.
      _into(g,ALLOY,0.29,0.32,0.36,false)
      for i in range(6) { for s in [1.0,-1.0] {
            def f64 q=float(s),a=1.0471975512*float(i)
            _arm(a+q*0.150,[[0.060,0.0150,0.072,q*0.10],[0.095,0.0120,0.070,q*0.03],[0.140,0.0115,0.076,0.0],[0.175,0.0125,0.086,-q*0.01],[0.2005,0.0190,0.094,-q*0.02]],0.036,0.004)
         } }
      _centre(g,0.082,0.068,6)
      return
   }
   if style==1 {
      _into(g,ALLOY,0.64,0.67,0.70,false)
      for i in range(5) {
         _arm(1.2566370614*float(i),[[0.066,0.0440,0.080,0.0],[0.082,0.0355,0.083,0.0],[0.100,0.0305,0.084,0.0],[0.122,0.0290,0.085,0.0],[0.144,0.0300,0.087,0.0],[0.164,0.0335,0.089,0.0],[0.180,0.0395,0.092,0.0],[0.192,0.0480,0.095,0.0],[0.2005,0.0600,0.097,0.0]],0.040,0.009)
      }
      _centre(g,0.081,0.070,5)
      return
   }
   if style==2 {
      ;; Slim and deep: the face falls away from the lip to the hub.
      _into(g,ALLOY,0.64,0.67,0.70,false)
      for i in range(10) {
         _arm(0.62831853072*float(i),[[0.055,0.0165,0.046,0.0],[0.074,0.0125,0.049,0.0],[0.098,0.0105,0.056,0.0],[0.128,0.0100,0.067,0.0],[0.156,0.0105,0.079,0.0],[0.180,0.0130,0.090,0.0],[0.2005,0.0200,0.097,0.0]],0.028,0.0035)
      }
      _centre(g,0.050,0.060,5)
      return
   }
   if style==3 {
      ;; Two families of bars cross into a net, bolted round a wide lip.
      _into(g,ALLOY,0.64,0.67,0.70,false)
      for i in range(12) { for s in [1.0,-1.0] {
            def f64 q=float(s),x=q>0.0 ? 0.0 : 0.0012
            _arm(0.52359877560*float(i),[[0.058,0.0092,0.070+x,0.0],[0.090,0.0076,0.073+x,q*0.070],[0.125,0.0070,0.078+x,q*0.150],[0.160,0.0072,0.084+x,q*0.225],[0.2005,0.0105,0.090+x,q*0.300]],0.024,0.0026)
         } }
      _ring([[0.074,0.206],[0.094,0.206],[0.0955,0.202],[0.0945,0.188],[0.090,0.185],[0.074,0.185]],56)
      _centre(g,0.074,0.062,0)
      _into(g,METAL,0.80,0.82,0.84,false)
      _studs(24,0.1955,0.095,0.0036,0.004)
      return
   }
   if style==4 {
      ;; Fan blades that sweep as they reach out, closed by a thin ring.
      _into(g,ALLOY,0.64,0.67,0.70,false)
      for i in range(16) {
         _arm(0.39269908170*float(i),[[0.060,0.0105,0.066,0.0],[0.085,0.0120,0.074,0.035],[0.112,0.0140,0.081,0.090],[0.140,0.0165,0.087,0.165],[0.168,0.0200,0.092,0.260],[0.2005,0.0250,0.096,0.385]],0.034,0.0045)
      }
      _ring([[0.080,0.206],[0.0985,0.206],[0.100,0.202],[0.0995,0.192],[0.096,0.189],[0.080,0.189]],56)
      _centre(g,0.072,0.066,5)
      return
   }
   if style==5 {
      ;; Six flat, heavy spokes with a pocket milled in each.
      _into(g,ALLOY,0.64,0.67,0.70,false)
      for i in range(6) {
         _arm(1.0471975512*float(i),[[0.062,0.0330,0.086,0.0],[0.080,0.0275,0.088,0.0],[0.110,0.0260,0.089,0.0],[0.145,0.0275,0.091,0.0],[0.172,0.0330,0.094,0.0],[0.190,0.0430,0.096,0.0],[0.2005,0.0560,0.098,0.0]],0.046,0.005)
      }
      _centre(g,0.090,0.070,6)
      _into(g,TRIM,0.075,0.080,0.090,false)
      for i in range(6) {
         _arm(1.0471975512*float(i),[[0.088,0.0060,0.0893,0.0],[0.098,0.0110,0.0897,0.0],[0.145,0.0120,0.0920,0.0],[0.166,0.0135,0.0945,0.0],[0.174,0.0080,0.0953,0.0]],0.004,0.0006)
      }
      return
   }
   ;; Pressed steel: a dish with ten round windows under a plain cap.
   _into(g,ALLOY,0.58,0.60,0.62,false)
   _ring([[0.050,0.124],[0.064,0.124],[0.066,0.114],[0.064,0.098],[0.052,0.080],[0.034,0.062],[0.030,0.040],[0.030,0.0]],40)
   for i in range(10) {
      _arm(0.62831853072*float(i),[[0.120,0.0380,0.064,0.0],[0.130,0.0290,0.063,0.0],[0.140,0.0225,0.062,0.0],[0.152,0.0195,0.062,0.0],[0.164,0.0225,0.063,0.0],[0.176,0.0320,0.065,0.0],[0.186,0.0480,0.068,0.0],[0.2005,0.0640,0.074,0.0]],0.010,0.003)
   }
   _into(g,METAL,0.80,0.82,0.84,false)
   _studs(5,0.050,0.034,0.0100,0.014)
   _into(g,TRIM,0.09,0.095,0.105,false)
   _ring([[0.028,0.034],[0.050,0.034],[0.058,0.028],[0.061,0.0]],24)
}

fn _rally_tyre() {
   ;; Between the road and the mud set: open shoulders, closed centre.
   _into("tyre_rally",RUBBER,0.030,0.031,0.034,false)
   _lathe([0.0,0.0,0.0],[1.0,0.0,0.0],[[-0.105,0.222],[-0.124,0.236],[-0.137,0.262],[-0.137,0.290],[-0.128,0.314],[-0.108,0.3260],[-0.040,0.3290],[0.040,0.3290],[0.108,0.3260],[0.128,0.314],[0.137,0.290],[0.137,0.262],[0.124,0.236],[0.105,0.222]],56)
   for i in range(36) {
      def f64 a=6.283185307179586*float(i)/36.0
      for s in [1.0,-1.0] {
         def f64 q=float(s),b=a+(q>0.0 ? 0.0 : 0.0872665),c=cos(b),d=sin(b)
         ;; Shoulder lug folded over the edge, then the slanted centre block.
         _block([0.105*q,0.3290*c,0.3290*d],[0.0235,-0.0040*q*c,-0.0040*q*d],[0.0036*q,0.0115*c,0.0115*d],[0.0,-0.0185*d,0.0185*c],0.0025)
         if i%2==0 { _block([0.1335*q,0.3040*c,0.3040*d],[0.0052,0.0,0.0],[0.0,0.0140*c,0.0140*d],[0.0,-0.0150*d,0.0150*c],0.0022) }
         _block([0.037*q,0.3320*c,0.3320*d],[0.0310,-0.0090*q*d,0.0090*q*c],[0.0,0.0110*c,0.0110*d],[-0.0060*q,-0.0160*d,0.0160*c],0.0025)
      }
   }
   _lathe([0.0,0.0,0.0],[1.0,0.0,0.0],[[0.1335,0.252],[0.1385,0.248],[0.131,0.244]],56)
}

fn _wheels() {
   _drop=0.0
   _cell=9.0
   ;; Tyre: two grooves round it and blocks cut across the shoulders.
   for flat in [false,true] {
      _into(flat ? "tyre_flat" : "tyre",RUBBER,0.030,0.031,0.034,false)
      def full=[[-0.105,0.222,0.0],[-0.128,0.240,0.0],[-0.137,0.268,0.0],[-0.135,0.296,0.0],[-0.126,0.317,1.0],[-0.108,0.330,1.0],[-0.052,0.3315,1.0],[-0.049,0.319,0.0],[-0.037,0.319,0.0],[-0.034,0.332,0.0],[0.034,0.332,0.0],[0.037,0.319,0.0],[0.049,0.319,0.0],[0.052,0.3315,1.0],[0.108,0.330,1.0],[0.126,0.317,1.0],[0.135,0.296,0.0],[0.137,0.268,0.0],[0.128,0.240,0.0],[0.105,0.222,0.0]]
      def slack=[[-0.105,0.222,0.0],[-0.150,0.228,0.0],[-0.166,0.246,0.0],[-0.160,0.262,1.0],[-0.120,0.274,1.0],[-0.052,0.277,1.0],[-0.049,0.267,0.0],[-0.037,0.267,0.0],[-0.034,0.278,0.0],[0.034,0.278,0.0],[0.037,0.267,0.0],[0.049,0.267,0.0],[0.052,0.277,1.0],[0.120,0.274,1.0],[0.160,0.262,1.0],[0.166,0.246,0.0],[0.150,0.228,0.0],[0.105,0.222,0.0]]
      def profile=flat ? slack : full
      def int blocks=30
      mut list rows=[]
      for i in range(blocks) {
         for k in [[0.0,0.0],[0.74,0.0],[0.79,1.0],[0.95,1.0]] {
            def f64 a=6.283185307179586*(float(i)+float(k[0]))/float(blocks)
            mut list row=[]
            for q in profile {
               ;; The two shoulders are half a block out of step.
               def f64 b=a+(float(q[0])>0.0 ? 0.105 : 0.0)*(float(q[2])>0.0 ? 1.0 : 0.0)
               def f64 rr=float(q[1])-0.0085*float(k[1])*float(q[2])
               row=row.append([float(q[0]),rr*cos(b),rr*sin(b)])
            }
            rows=rows.append(row)
         }
      }
      rows=rows.append(rows[0])
      _skin(rows)
   }
   _road_wheel()
   ;; Alternating, swept mud lugs and a bolted beadlock ring.
   _into("tyre",RUBBER,0.057,0.061,0.069,true)
   for i in range(24) {
      def f64 a=6.283185307*float(i)/24.0,c=cos(a),s=sin(a)
      _block([0.063,0.331*c,0.331*s],[0.061,-0.028*s,0.028*c],[0.0,0.014*c,0.014*s],[0.0,-0.018*s,0.018*c],0.004)
   }
   _into("rim",METAL,0.19,0.20,0.23,false)
   _lathe([0.0,0.0,0.0],[1.0,0.0,0.0],[[0.115,0.239],[0.132,0.235],[0.132,0.211],[0.115,0.208]],48)
   _into("rim",METAL,0.73,0.75,0.77,false)
   for i in range(20) {
      def f64 a=6.283185307*float(i)/20.0
      _tube([0.13,0.223*cos(a),0.223*sin(a)],[0.14,0.223*cos(a),0.223*sin(a)],0.007,6)
   }
   ;; Rim: barrel and lip, then the faces of every set.
   _into("rim",ALLOY,0.29,0.32,0.36,false)
   _lathe([0.0,0.0,0.0],[1.0,0.0,0.0],[[-0.108,0.206],[-0.114,0.224],[-0.111,0.238],[-0.098,0.238]],40)
   _lathe([0.0,0.0,0.0],[1.0,0.0,0.0],[[0.100,0.227],[0.116,0.228],[0.120,0.222],[0.114,0.208],[0.070,0.200],[0.050,0.198],[-0.108,0.206]],40)
   for k in range(WHEELS().len) { if k>1 { _barrel(to_str(WHEELS()[k][2]),k==6 ? 0.080 : 0.100) } _rim_face(k) }
   _rally_tyre()
   ;; Brake disc, turning with the wheel.
   _into("rotor",LAMP,0.50,0.50,0.52,false)
   _lathe([-0.015,0.0,0.0],[1.0,0.0,0.0],[[-0.014,0.080],[-0.014,0.160],[0.014,0.160],[0.014,0.080]],36)
   _into("rim",TRIM,0.06,0.06,0.065,false)
   _lathe([-0.015,0.0,0.0],[1.0,0.0,0.0],[[0.016,0.0],[0.016,0.092],[0.030,0.070],[0.045,0.050],[0.045,0.0]],20)
   for i in range(20) {
      def f64 a=6.283185307179586*float(i)/20.0,r=i%2==0 ? 0.112 : 0.140
      _lathe([-0.015,r*cos(a),r*sin(a)],[1.0,0.0,0.0],[[0.0143,0.0062],[0.0147,0.0]],8)
   }
   ;; Vanes between the two faces of the disc.
   _into("rotor",TRIM,0.10,0.10,0.105,false)
   for i in range(24) {
      def f64 a=0.2617993878*float(i),c=cos(a),d=sin(a)
      _block([-0.015,0.1604*c,0.1604*d],[0.0050,0.0,0.0],[0.0,0.0012*c,0.0012*d],[0.0,-0.0110*d,0.0110*c],0.0)
   }
   ;; Caliper and hub carrier stay still. The caliper wraps the disc: two
   ;; halves bridged over its edge, with the pistons standing proud.
   _into("hub",TRIM,0.86,0.36,0.03,false)
   for s in [1.0,-1.0] { _arc(s>0.0 ? 0.0035 : -0.056,s>0.0 ? 0.0260 : -0.0335,0.108,0.180,1.62,2.42,8) }
   _arc(-0.040,0.010,0.166,0.186,1.70,2.34,8)
   for i in range(3) {
      def f64 a=1.78+0.24*float(i),y=0.140*cos(a),z=0.140*sin(a)
      _lathe([0.0,y,z],[1.0,0.0,0.0],[[0.020,0.0165],[0.0290,0.0165],[0.0310,0.0140],[0.0300,0.0100],[0.0300,0.0]],14)
   }
   _into("hub",TRIM,0.05,0.052,0.058,false)
   _tube([-0.045,0.0,0.0],[-0.13,0.0,0.0],0.041,10)
}

;; The clean road set: a grooved tyre on a one-piece rim whose five broad
;; spokes flare into the hub and the barrel. The proportions were studied on
;; "Spoon SW388 (Low&High Poly)" by Martin Trafas (CC BY 4.0),
;; https://sketchfab.com/3d-models/spoon-sw388-lowhigh-poly-069b86d4b4a2492e92eb3349805479f9
fn _road_wheel() {
   _into("tyre_road",RUBBER,0.026,0.027,0.030,false)
   def half=[[-0.105,0.222],[-0.122,0.234],[-0.133,0.256],[-0.137,0.284],[-0.133,0.310],[-0.122,0.330],[-0.104,0.3415],[-0.074,0.3445],[-0.072,0.337],[-0.060,0.337],[-0.058,0.3450],[-0.008,0.3452],[-0.006,0.337]]
   mut list profile=[]
   for q in half { profile=profile.append(q) }
   for i in range(half.len) { def q=half[half.len-1-i] profile=profile.append([-float(q[0]),q[1]]) }
   _lathe([0.0,0.0,0.0],[1.0,0.0,0.0],profile,64)
   ;; Shoulder blocks give the tread an edge; a bead and lettering the wall.
   for s in [1.0,-1.0] {
      for i in range(44) {
         def f64 a=6.283185307179586*(float(i)+(float(s)>0.0 ? 0.0 : 0.5))/44.0,ca=cos(a),sa=sin(a),x=0.099*float(s)
         _block([x,0.3400*ca,0.3400*sa],[0.021,0.0,0.0],[0.0,0.0062*ca,0.0062*sa],[0.004*float(s),-0.0165*sa,0.0165*ca],0.0022)
      }
   }
   _lathe([0.0,0.0,0.0],[1.0,0.0,0.0],[[0.1335,0.254],[0.1355,0.250],[0.131,0.247]],64)
   _into("tyre_road",RUBBER,0.30,0.31,0.32,false)
   for w in range(2) { for i in range(7) {
         def f64 a=3.141592653589793*float(w)+0.105*(float(i)-3.0),ca=cos(a),sa=sin(a),wide=i%3==1 ? 0.0060 : 0.0095
         _block([0.1364,0.287*ca,0.287*sa],[0.0012,0.0,0.0],[0.0,0.0085*ca,0.0085*sa],[0.0,-wide*sa,wide*ca],0.0005)
      } }
   _barrel("rim_road",0.100)
}

;; A curved bar round the axle, closed on every side: from x0 to x1 across,
;; r0 to r1 out, angle a0 to a1.
fn _arc(f64 x0,f64 x1,f64 r0,f64 r1,f64 a0,f64 a1,int n) {
   mut list rows=[]
   for i in range(n+1) {
      def f64 a=a0+(a1-a0)*float(i)/float(n),c=cos(a),d=sin(a)
      rows=rows.append([[x0,r0*c,r0*d],[x0,r1*c,r1*d],[x1,r1*c,r1*d],[x1,r0*c,r0*d],[x0,r0*c,r0*d]])
   }
   _skin(rows)
   def a=rows[0],b=rows[n]
   _quad(a[0],a[1],a[2],a[3]) _quad(b[3],b[2],b[1],b[0])
}

;; ---- From triangles to meshes ------------------------------------------------------
def f64 CREASE=0.80

fn normals(dict part,int from=0) {
   "Point every vertex the way its faces look, after vertices moved."
   def int n=int(part["n"]),t=int(part["tris"])
   def ptr p=part["pos"],m=part["nor"],idx=part["idx"]
   mut int i=0
   while i<3*n { write_f(m,i,0.0) i+=1 }
   i=0
   while i<t {
      def int a=3*int(load32(idx,12*i)),b=3*int(load32(idx,12*i+4)),c=3*int(load32(idx,12*i+8))
      def f64 ux=read_f(p,b)-read_f(p,a),uy=read_f(p,b+1)-read_f(p,a+1),uz=read_f(p,b+2)-read_f(p,a+2)
      def f64 vx=read_f(p,c)-read_f(p,a),vy=read_f(p,c+1)-read_f(p,a+1),vz=read_f(p,c+2)-read_f(p,a+2)
      def f64 x=uy*vz-uz*vy,y=uz*vx-ux*vz,z=ux*vy-uy*vx
      write_f(m,a,read_f(m,a)+x) write_f(m,a+1,read_f(m,a+1)+y) write_f(m,a+2,read_f(m,a+2)+z)
      write_f(m,b,read_f(m,b)+x) write_f(m,b+1,read_f(m,b+1)+y) write_f(m,b+2,read_f(m,b+2)+z)
      write_f(m,c,read_f(m,c)+x) write_f(m,c+1,read_f(m,c+1)+y) write_f(m,c+2,read_f(m,c+2)+z)
      i+=1
   }
   i=0
   while i<n {
      def f64 x=read_f(m,3*i),y=read_f(m,3*i+1),z=read_f(m,3*i+2),d=1.0/sqrt(x*x+y*y+z*z+1e-30)
      write_f(m,3*i,x*d) write_f(m,3*i+1,y*d) write_f(m,3*i+2,z*d)
      i+=1
   }
}

;; Corners at one place whose faces meet at less than about 37 degrees share a
;; vertex, so curves shade smoothly and folds stay sharp.
fn _weld(int want) dict {
   mut int tris=0,i=0
   while i<_count { if int(read_f(_soup,i*REC+9))==want { tris+=1 } i+=1 }
   if tris==0 { return {} }
   def int size=1<<17
   def ptr table=malloc(4*size),next=malloc(4*3*tris+16)
   memset(table,255,4*size)
   def ptr pos=f64buf_new(9*tris),face=f64buf_new(9*tris),idx=malloc(12*tris),col=malloc(12*tris)
   mut int n=0,out=0
   i=0
   while i<_count {
      def int o=i*REC
      if int(read_f(_soup,o+9))==want {
         def f64 ax=read_f(_soup,o),ay=read_f(_soup,o+1),az=read_f(_soup,o+2)
         def f64 ux=read_f(_soup,o+3)-ax,uy=read_f(_soup,o+4)-ay,uz=read_f(_soup,o+5)-az
         def f64 vx=read_f(_soup,o+6)-ax,vy=read_f(_soup,o+7)-ay,vz=read_f(_soup,o+8)-az
         mut f64 fx=uy*vz-uz*vy,fy=uz*vx-ux*vz,fz=ux*vy-uy*vx
         def f64 d=1.0/sqrt(fx*fx+fy*fy+fz*fz+1e-30)
         fx*=d fy*=d fz*=d
         def int ink=int(read_f(_soup,o+10))
         mut int k=0
         while k<3 {
            def f64 x=read_f(_soup,o+3*k),y=read_f(_soup,o+3*k+1),z=read_f(_soup,o+3*k+2)
            def int gx=int(x*5000.0+50000.5),gy=int(y*5000.0+50000.5),gz=int(z*5000.0+50000.5)
            def int h=(gx*73856093+gy*19349663+gz*83492791)&(size-1)
            mut int at=int(load32(table,4*h)),found= -1
            while at>=0 && at<n && found<0 {
               def f64 ex=read_f(pos,3*at)-x,ey=read_f(pos,3*at+1)-y,ez=read_f(pos,3*at+2)-z
               if ex*ex+ey*ey+ez*ez<4e-8 && (int(load32(col,4*at))&0xffffffff)==(ink&0xffffffff) &&
               read_f(face,3*at)*fx+read_f(face,3*at+1)*fy+read_f(face,3*at+2)*fz>CREASE { found=at }
               at=int(load32(next,4*at))
            }
            if found<0 {
               found=n n+=1
               write_f(pos,3*found,x) write_f(pos,3*found+1,y) write_f(pos,3*found+2,z)
               write_f(face,3*found,fx) write_f(face,3*found+1,fy) write_f(face,3*found+2,fz)
               store32(col,ink,4*found)
               store32(next,int(load32(table,4*h)),4*found)
               store32(table,found,4*h)
            }
            store32(idx,found,12*out+4*k)
            k+=1
         }
         out+=1
      }
      i+=1
   }
   free(table) free(next)
   def part={"group":_parts[want][0],"finish":int(_parts[want][1]),"n":n,"tris":out,"pos":pos,"nor":face,"idx":idx,"col":col}
   normals(part)
   part
}

fn _keep_pane(dict part) {
   ;; Glass corners in the pane's own plane: sideways and up. Side windows
   ;; run front to back, the screens left to right.
   def str g=to_str(part["group"])
   def int across=_starts(g,"glass_door") || _starts(g,"glass_quarter") ? 2 : 0
   def ptr p=part["pos"],idx=part["idx"]
   mut list tris=[],ends=[[1e9,0.0,0.0],[1e9,0.0,0.0],[1e9,0.0,0.0],[1e9,0.0,0.0]]
   mut f64 a0=1e9,a1=-1e9,b0=1e9,b1=-1e9
   for i in range(int(part["n"])) {
      def f64 a=read_f(p,3*i+across),b=read_f(p,3*i+1)
      a0=low(a0,a) a1=high(a1,a) b0=low(b0,b) b1=high(b1,b)
   }
   def f64 wide=high(1e-6,a1-a0),tall=high(1e-6,b1-b0)
   for i in range(int(part["n"])) {
      def f64 a=read_f(p,3*i+across),b=read_f(p,3*i+1),u=(a-a0)/wide,v=(b-b0)/tall
      ;; Corners in the order (0,0), (1,0), (0,1), (1,1).
      for k in range(4) {
         def f64 far=abs(u-float(k&1))+abs(v-float(k>>1))
         if far<float(ends[k][0]) { ends[k]=[far,a,b] }
      }
   }
   for t in range(int(part["tris"])) {
      mut list row=[]
      for k in range(3) {
         def int i=int(load32(idx,12*t+4*k))
         row=row.append([read_f(p,3*i),read_f(p,3*i+1),read_f(p,3*i+2)])
      }
      tris=tris.append(row)
   }
   _panes[g]=[across,ends,tris]
}

fn screen(str group,f64 u,f64 v) list {
   "A point of a glass pane, u and v 0..1 across and up it, on the car (origin at the centre of mass)."
   if !_panes.contains(group) { return [0.0,0.0,0.0] }
   def pane=_panes[group],ends=pane[1]
   def int c=int(pane[0]),d=2-c
   mut f64 a=0.0,b=0.0
   for k in range(4) {
      def f64 share=((k&1)==1 ? u : 1.0-u)*((k>>1)==1 ? v : 1.0-v)
      a+=share*float(ends[k][1]) b+=share*float(ends[k][2])
   }
   ;; Seat it on the triangle there, or on the plane of the nearest one.
   mut f64 best=1e9,deep=0.0
   for t in pane[2] {
      def p=t[0],q=t[1],r=t[2]
      def f64 qa=float(q[c])-float(p[c]),qb=float(q[1])-float(p[1]),ra=float(r[c])-float(p[c]),rb=float(r[1])-float(p[1])
      def f64 area=qa*rb-qb*ra
      if abs(area)<1e-9 { continue }
      def f64 x=((a-float(p[c]))*rb-(b-float(p[1]))*ra)/area,y=(qa*(b-float(p[1]))-qb*(a-float(p[c])))/area
      def f64 out=high(0.0,-x)+high(0.0,-y)+high(0.0,x+y-1.0)
      if out<best {
         best=out
         deep=float(p[d])+x*(float(q[d])-float(p[d]))+y*(float(r[d])-float(p[d]))
         if out==0.0 { break }
      }
   }
   if c==0 { return [a,b,deep] }
   return [deep,b,a]
}

fn _starts(str a,str b) bool { a.len>=b.len && a[:b.len]==b }

;; Optional local source by James Rooney Barker. CC BY-NC 4.0
;; https://sketchfab.com/3d-models/low-poly-stylized-audi-sport-quattro-s1-e2-88d75e213a2549f5a64314aebec93ca2
;; https://creativecommons.org/licenses/by-nc/4.0/
;; Keep only the body, cage, glazing, doors and aero. Use the model's
;; unposed centimetre coordinates. The original drivers, wheel poses,
;; textures and landscape never enter the game.
fn _stream(dict model,int index,int wide) list {
   def doc=model["doc"],acc=doc.get("accessors",[]),views=doc.get("bufferViews",[])
   if index<0 || index>=acc.len { return [] }
   def a=acc[index]
   def int n=int(a.get("count",0)),v=int(a.get("bufferView",-1)),size=4*wide
   if v<0 || v>=views.len || n<=0 || n>60000 || a.get("componentType")!=(wide>1 ? 5126 : 5125) || a.get("type")!=(wide==3 ? "VEC3" : (wide==2 ? "VEC2" : "SCALAR")) { return [] }
   def bv=views[v]
   def int stride=int(bv.get("byteStride",size)),start=int(bv.get("byteOffset",0)),off=int(a.get("byteOffset",0)),bytes=int(bv.get("byteLength",0))
   if stride<size || stride>252 || start<0 || off<0 || bytes<0 || start>model["bin"].len || bytes>model["bin"].len-start || off>bytes-size || n-1>(bytes-off-size)/stride { return [] }
   [start+off,stride,n]
}

fn _podded(list pts) bool {
   mut bool pod=true,arm=true,stud=true
   for q in pts {
      def f64 x=abs(float(q[0])),y=float(q[1]),z=float(q[2])
      if x<0.02 || x>0.58 || y< -0.15 || y>0.49 || z<2.225 { pod=false }
      if x<0.725 || x>0.825 || y<0.012 || y>0.068 || z<2.09 || z>2.20 { stud=false }
      if x<0.25 || x>0.32 || y<0.33 || y>0.47 || z<2.08 || z>2.36 { arm=false }
   }
   pod || arm || stud
}

fn _latch(list pts) bool {
   for q in pts { if abs(float(q[0]))<0.59 || abs(float(q[0]))>0.70 || float(q[1])<0.405 || float(q[2])<1.975 || float(q[2])>2.056 { return false } }
   _gap(pts[0],pts[1])<0.10 && _gap(pts[1],pts[2])<0.10 && _gap(pts[0],pts[2])<0.10
}

fn _hood_y(f64 z) f64 {
   def rows=[[0.70,0.5735],[0.95,0.5735],[1.19,0.5570],[1.43,0.5380],[1.67,0.5125],[1.91,0.4810],[2.00,0.4640],[2.10,0.4260]]
   for i in range(rows.len-1) {
      def a=rows[i],b=rows[i+1]
      if z<=float(b[0]) { return float(a[1])+(float(b[1])-float(a[1]))*(z-float(a[0]))/(float(b[0])-float(a[0])) }
   }
   0.4260
}

fn _hood() {
   ;; One clean bonnet over the source's broken slots and patches: a flat
   ;; crown, a single crease each side, edges turned down all round.
   def f64 keep=_cell
   _cell=1.0
   _body("shell",false)
   mut list rows=[]
   for i in range(17) {
      def f64 t=high(0.0,low(1.0,float(i-1)/14.0)),z=0.735+1.345*t,lip=i==0 || i==16 ? 0.030 : 0.0
      def f64 y=_hood_y(z)-lip,fade=low(1.0,high(0.0,(z-1.80)/0.27)),k=1.0-0.52*fade*fade*(3.0-2.0*fade)
      mut list row=[]
      for q in [[-0.645,0.075],[-0.640,0.047],[-0.500,0.027],[-0.462,0.0135],[-0.440,0.0095],[-0.22,0.003],[0.0,0.0],[0.22,0.003],[0.440,0.0095],[0.462,0.0135],[0.500,0.027],[0.640,0.047],[0.645,0.075]] {
         row=row.append([q[0],y-k*float(q[1]),z])
      }
      rows=rows.append(row)
   }
   _skin(rows)
   ;; Two banks of louvres in the crown.
   _dark("shell")
   for i in range(4) {
      def f64 z=1.30+0.052*float(i)
      _tilted(0.235,_hood_y(z)+0.001,z,0.225,0.012,0.022,0.12,0.003)
   }
   _cell=keep
}

fn _ringed(list pts) bool {
   for q in pts { if abs(float(q[0]))>0.17 || float(q[1])<0.19 || float(q[1])>0.31 || float(q[2])<2.186 { return false } }
   ;; Not the panel behind them, whose triangles span the whole grille.
   _gap(pts[0],pts[1])<0.09 && _gap(pts[1],pts[2])<0.09
}

fn _popup(f64 x,f64 y,f64 z,f64 w,f64 h,f64 d,f64 r) {
   ;; A raised headlamp: a soft-edged hood growing out of the bonnet, its
   ;; leaning face set with a fluted lens in a dark surround.
   def f64 keep=_cell
   _cell=1.0
   _body("shell")
   mut list rows=[]
   for i in range(9) {
      def f64 t=high(0.0,low(1.0,float(i-1)/6.0)),end=i==0 || i==8 ? 0.0 : 1.0
      def f64 top=h*(1.0-0.92*t*t),wide=0.5*w*(1.0-0.08*t)
      mut list row=[]
      for k in range(33) {
         def list q=_round(6.283185307179586*float(k%32)/32.0,4.0)
         def f64 v=0.5*(1.0+end*float(q[1]))
         row=row.append([x+wide*end*float(q[0]),y+top*v,z-d*t-0.25*h*v*(1.0-t)])
      }
      rows=rows.append(row)
   }
   _closed(rows)
   def list f=[0.0,0.2425,0.9701],u=[0.0,0.9701,-0.2425],side=[1.0,0.0,0.0]
   def list at=[x,y+0.575*h,z-0.144*h]
   _dark("shell")
   _slabbed(at,side,u,f,w*0.86,h*0.70,0.010,0.004)
   ;; One wide lamp: chrome frame, clear lens, bright core, fine flutes.
   _into("shell",METAL,0.78,0.80,0.83,true)
   _slabbed(_mix3(at,f,0.006,u,0.0,side,0.0),side,u,f,w*0.80,h*0.64,0.012,0.005)
   _spot("lamp_head_l",at,f,r*1.5,"shell")
   _into("lamp_head_l",LAMP,0.80,0.85,0.92,true)
   _slabbed(_mix3(at,f,0.011,u,0.0,side,0.0),side,u,f,w*0.75,h*0.54,0.012,0.005)
   _into("lamp_head_l",LAMP,1.0,1.0,1.0,true)
   _lathe(_mix3(at,f,0.012,u,0.0,side,0.0),f,[[0.0,h*0.24],[0.008,h*0.20],[0.011,0.0]],28)
   _into("shell",METAL,0.52,0.56,0.61,true)
   for i in range(9) { if i!=4 { _slabbed(_mix3(at,f,0.0172,u,0.0,side,w*0.0825*(float(i)-4.0)),side,u,f,0.0022,h*0.52,0.0012,0.0003) } }
   _cell=keep
}

fn _body_glb() bool {
   def str file=cmn.env_trim("NY_VEHICLE_GLB")
   def model=compose.open_model(file!="" ? file : path_resolve_repo_asset("tmp/models/low_poly_stylized_audi_sport_quattro_s1_e2.glb"))
   if !model.get("ok",false) || !is_bytes(model.get("bin",nil)) { return false }
   def ptr data=model["bin"]
   def groups={"Chassis_QuattroMaterial_0":"shell","RollCage_QuattroMaterial_0":"frame",
      "Doors_QuattroMaterial_0":"door","Spoiler_QuattroMaterial_0":"wing","Wipers_QuattroMaterial_0":"wipers",
      "FrontBumper_QuattroMaterial_0":"bumper_f","Windows_QuattroMaterial_0":"trim","Windows_WindowsMaterial_0":"glass"}
   mut int count=0
   for mesh in model["doc"].get("meshes",[]) {
      def str part=to_str(groups.get(mesh.get("name",""),""))
      if part=="" { continue }
      for prim in mesh["primitives"] {
         def pos=_stream(model,int(prim["attributes"].get("POSITION",-1)),3)
         def idx=_stream(model,int(prim.get("indices",-1)),1)
         if pos.len!=3 || idx.len!=3 || int(idx[2])%3!=0 || _count+int(idx[2])/3>CAP-130000 { return false }
         mut int i=0
         while i<int(idx[2]) {
            mut list pts=[]
            for j in range(3) {
               def int k=int(load32(data,int(idx[0])+(i+j)*int(idx[1])))
               if k<0 || k>=int(pos[2]) { return false }
               def int a=int(pos[0])+k*int(pos[1])
               pts=pts.append([load32_f32(data,a)*0.0092,load32_f32(data,a+4)*0.01-0.42,load32_f32(data,a+8)*0.01+0.17])
            }
            def f64 x=(float(pts[0][0])+float(pts[1][0])+float(pts[2][0]))/3.0
            def f64 y=(float(pts[0][1])+float(pts[1][1])+float(pts[2][1]))/3.0
            def f64 z=(float(pts[0][2])+float(pts[1][2])+float(pts[2][2]))/3.0
            def str suffix=x>0.0 ? "_l" : "_r"
            ;; The Quattro stores all window seals together. The front
            ;; surrounds end at the B-pillar and move with their doors.
            def bool door_seal=part=="trim" && abs(x)>0.65 && z> -0.51 && z<0.38 &&
            abs(float(pts[0][0]))>0.65 && abs(float(pts[1][0]))>0.65 && abs(float(pts[2][0]))>0.65 &&
            float(pts[0][2])<0.38 && float(pts[1][2])<0.38 && float(pts[2][2])<0.38
            def str g=part=="door" || door_seal ? "door"+suffix : part
            ;; The covered lamp pods hung in front of the grille stay out: the
            ;; nose behind them has its own places for lamps.
            if part=="bumper_f" && _podded(pts) { i+=3 continue }
            if part=="shell" && _latch(pts) { i+=3 continue }
            ;; A plate stuck on one side of the panel under the wing.
            if part=="wing" && x>0.14 && x<0.62 && y>0.62 && y<0.77 && z< -2.10 { i+=3 continue }
            if part=="glass" {
               def str pane=abs(float(pts[0][0]))>0.65 && abs(float(pts[1][0]))>0.65 && abs(float(pts[2][0]))>0.65 ? (z< -0.5 ? "glass_quarter" : "glass_door")+suffix : (z>0.0 ? "glass_front" : "glass_rear")
               _into(pane,GLASS,0.28,0.37,0.45)
            } elif part=="trim" || part=="wipers" || y< -0.19 || (z>2.26 && y<0.24) { _dark(g,false) }
            elif part=="frame" { _into(g,METAL,0.29,0.32,0.34) }
            elif part=="bumper_f" && _ringed(pts) { _into(g,METAL,0.78,0.80,0.83) }
            ;; Wheel wells, the lamp pods with the grille behind them, and the
            ;; tailpipe were all in body colour.
            elif (part=="shell" || part=="bumper_f") && abs(x)<0.80 && (y+0.11)*(y+0.11)+low((z-1.15)*(z-1.15),(z+1.15)*(z+1.15))<0.23 { _dark(g,false) }
            elif z>2.18 && abs(x)<0.47 && y<(z>2.26 ? 0.60 : 0.36) { _dark(g,false) }
            elif (z< -1.86 && y< -0.10) || (part=="shell" && z< -1.30 && y< -0.12 && (abs(x)<0.76 || y< -0.17)) { _dark(g,false) }
            else { _body(g,false) }
            _flat3(pts[0],pts[1],pts[2])
            if part!="glass" && part!="wing" && part!="mirror_l" && part!="mirror_r" && part!="grille" && y>0.12 && z> -1.70 && z<0.72 { _lining(g,pts[0],pts[1],pts[2]) }
            i+=3
         }
         if part=="shell" { count+=1 }
      }
   }
   if count!=1 { return false }
   _hood()
   ;; Follow the trailing edges of the imported two-element airfoil.
   _wing_trim(0.920,1.164,-2.136,1.008,-2.050)
   _dark("wing")
   _tube([0.910,1.16,-2.151],[0.910,1.026,-1.99],0.011,10)
   _tube([0.910,1.026,-1.99],[0.910,0.961,-1.80],0.011,10)
   ;; Twin headlamps in the square recess, fogs in the ducts, indicators
   ;; on the corners, and slats across the grille and the mouth below.
   _dark("bumper_f")
   _box(0.596,0.255,2.168,0.247,0.161,0.050,0.010)
   _box(0.596,0.335,2.187,0.251,0.014,0.051,0.005)
   _box(0.596,0.176,2.186,0.251,0.012,0.049,0.004)
   for x in [0.541,0.651] { _lamp("bumper_f","lamp_head_l",x,0.255,2.190,0.0500) }
   ;; Split eyebrow and lower intake ribs inside each housing.
   _into("lamp_head_l",LAMP,0.94,0.97,1.0,true)
   for x in [0.541,0.651] { _box(x,0.321,2.198,0.101,0.009,0.017,0.003) }
   _into("bumper_f",METAL,0.25,0.28,0.30,true)
   for x in [0.505,0.540,0.575,0.610,0.645,0.680] { _box(x,0.190,2.196,0.021,0.006,0.012,0.002) }
   _pane_lamp("bumper_f","lamp_fog_l",[0.490,0.030,2.215],[0.0,0.0,1.0],0.125,0.066,[0.98,0.86,0.42],4)
   _pane_lamp("bumper_f","signal_l",[0.782,0.040,2.152],[0.70,0.0,0.72],0.105,0.050,[1.0,0.42,0.01],3)
   _dark("bumper_f",false)
   _box(0.0,0.025,2.150,0.86,0.17,0.02)
   ;; Continuous grille surround, with the emblem left clear at centre.
   _box(0.0,0.345,2.198,0.959,0.014,0.024,0.004)
   _box(0.0,0.170,2.198,0.959,0.012,0.024,0.004)
   _into("bumper_f",TRIM,0.11,0.115,0.125,false)
   for i in range(4) { _box(0.0,-0.030+0.032*float(i),2.166,0.84,0.007,0.014,0.002) }
   _into("bumper_f",METAL,0.165,0.185,0.196,true)
   for i in range(6) { _box(0.316,0.184+0.029*float(i),2.204,0.307,0.006,0.012,0.002) }
   ;; The tail: one dark band across the whole panel, with lamps at its
   ;; ends and the plate between them.
   _dark("shell",false)
   _box(0.0,0.374,-2.185,1.660,0.270,0.080,0.016)
   _pane_lamp("shell","signal_l",[0.754,0.374,-2.226],[0.0,0.0,-1.0],0.090,0.150,[1.0,0.42,0.01],5)
   _pane_lamp("shell","lamp_tail_l",[0.575,0.374,-2.226],[0.0,0.0,-1.0],0.236,0.150,[0.90,0.028,0.018],5)
   _pane_lamp("shell","reverse_l",[0.396,0.374,-2.226],[0.0,0.0,-1.0],0.090,0.150,[0.84,0.87,0.92],5)
   _number([0.0,0.374,-2.227],0.0)
   ;; A louvred outlet in the panel under the wing.
   def list back=[0.0,-0.1622,-0.9868],up=[0.0,0.9868,-0.1622],wide=[-1.0,0.0,0.0]
   _dark("wing",false)
   _slabbed([0.0,0.646,-2.0870],wide,up,back,1.16,0.108,0.016,0.004)
   _into("wing",METAL,0.21,0.235,0.25,false)
   for i in range(4) { _slabbed(_mix3([0.0,0.646,-2.0870],back,0.010,up,0.024*(float(i)-1.5),wide,0.0),wide,up,back,1.12,0.008,0.008,0.002) }
   ;; Finish the rear apron with a low blade and two outlet collars.
   _dark("shell",false)
   _box(0.0,-0.088,-2.131,1.389,0.046,0.144,0.016)
   _dark("shell")
   _tilted(0.252,-0.119,-2.081,0.018,0.075,0.235,0.08,0.004)
   _tube([0.415,-0.169,-2.078],[0.415,-0.083,-2.078],0.014)
   ;; Both rolled tips and the particle origins share the same outlet plane.
   def list tip=[-0.415,-0.169,-2.02],out=[0.0,0.0,-1.0]
   _into("shell",METAL,0.62,0.60,0.57,true)
   _lathe(tip,out,[[0.0,0.0],[0.0,0.058],[0.205,0.058],[0.214,0.055],[0.214,0.049],[0.10,0.048]],28)
   _into("shell",TRIM,0.012,0.014,0.017,true)
   _lathe(tip,out,[[0.206,0.049],[0.198,0.046],[0.198,0.0]],28)
   true
}

;; ---- Two more shells ----------------------------------------------------------------
;; Both sources are optional local files under CC BY 4.0:
;; "Mazda RX7 Stylised" by SheldonJ99
;; https://sketchfab.com/3d-models/mazda-rx7-stylised-898e9be8c8964f6298188a2901216e80
;; "low-poly toyota AE-86 trueno" by AnonimProdaction228
;; https://sketchfab.com/3d-models/low-poly-toyota-ae-86-trueno-617dbdea8f75498f82bdc34de1d65a01
;; https://creativecommons.org/licenses/by/4.0/
;; Neither file separates its doors, and the hatch paints its windows and
;; lamps. Cut both along convex outlines instead: the sports body in side
;; view (z, y), the hatch in its texture layout (2048 a side).
fn _rect(f64 a0,f64 b0,f64 a1,f64 b1) list { return [[a0,b0],[a1,b0],[a1,b1],[a0,b1]] }

fn _seam(f64 a0,f64 b0,f64 a1,f64 b1,f64 w) list {
   def f64 a=a1-a0,b=b1-b0,k=w/sqrt(a*a+b*b)
   return [[a0-b*k,b0+a*k],[a1-b*k,b1+a*k],[a1+b*k,b1-a*k],[a0+b*k,b0-a*k]]
}

fn _shrink(list poly,f64 k) list {
   mut f64 a=0.0,b=0.0
   for p in poly { a+=float(p[0])/float(poly.len) b+=float(p[1])/float(poly.len) }
   mut list out=[]
   for p in poly { out=out.append([a+(float(p[0])-a)*k,b+(float(p[1])-b)*k]) }
   out
}

fn _flip(list poly) list { mut list out=[] for p in poly { out=out.append([1239.0-float(p[0]),float(p[1])]) } out }

fn _bounded(list poly) list {
   ;; The outline with its bounds and winding, for quick rejection.
   mut f64 a0=1e9,b0=1e9,a1=-1e9,b1=-1e9,area=0.0
   for i in range(poly.len) {
      def p=poly[i],q=poly[(i+1)%poly.len]
      def f64 a=float(p[0]),b=float(p[1])
      a0=low(a0,a) a1=high(a1,a) b0=low(b0,b) b1=high(b1,b)
      area+=a*float(q[1])-float(q[0])*b
   }
   return [poly,a0,b0,a1,b1,area<0.0 ? -1.0 : 1.0]
}

fn _sports_doors() list {
   return [_bounded(_rect(-0.577,0.243,0.595,0.888)),
      _bounded([[0.450,0.880],[0.275,1.042],[0.030,1.197],[-0.130,1.254],[-0.505,1.257],[-0.605,1.177],[-0.577,0.880]])]
}

fn _sports_regions() list {
   return [["dark",_bounded(_rect(-0.577,0.243,-0.570,0.93))],["dark",_bounded(_rect(0.588,0.243,0.595,0.888))]]
}

fn _hatch_doors() list {
   def one=[[834.0,788.0],[991.0,765.0],[1207.0,763.0],[1207.0,1245.0],[1008.0,1250.0],[834.0,1036.0]]
   return [_bounded(one),_bounded(_flip(one))]
}

fn _hatch_regions() list {
   mut list out=[["glass",_bounded(_rect(421.0,276.0,818.0,606.0))],["dark",_bounded(_rect(411.0,262.0,828.0,614.0))],
      ["glass",_bounded(_rect(417.0,1046.0,822.0,1304.0))]]
   def quarter=[[991.0,418.0],[962.0,403.0],[851.0,640.0],[851.0,776.0],[991.0,750.0]]
   def front=[[851.0,800.0],[991.0,785.0],[991.0,1192.0],[851.0,1024.0]]
   def sides=[["glass",_shrink(quarter,0.95)],["dark",quarter],["glass",_shrink(front,0.96)],["dark",front],
      ["dark",_rect(1016.0,812.0,1038.0,884.0)],["dark",[[1136.0,565.0],[1176.0,650.0],[1176.0,1392.0],[1136.0,1392.0]]],
      ["dark",_seam(834.0,788.0,991.0,765.0,3.0)],["dark",_seam(991.0,765.0,1207.0,763.0,3.0)],
      ["dark",_seam(1207.0,1245.0,1008.0,1250.0,3.0)],["dark",_seam(1008.0,1250.0,834.0,1036.0,3.0)],
      ["signal",_rect(884.0,36.0,964.0,92.0)],
      ["dark",_rect(695.0,28.0,1026.0,99.0)],
      ["signal",_rect(841.0,1844.0,910.0,1870.0)]]
   for r in sides { out=out.append([r[0],_bounded(r[1])]).append([r[0],_bounded(_flip(r[1]))]) }
   ;; Bonnet, grille, bumpers, then the plate and everything under the car.
   for r in [["dark",_rect(410.0,1300.0,824.0,1838.0)],["dark",_rect(320.0,1836.0,914.0,1890.0)],["dark",_rect(420.0,1912.0,816.0,1950.0)],
      ["dark",_rect(100.0,1890.0,1140.0,1917.0)],["dark",_rect(100.0,1944.0,1140.0,2060.0)],
      ["plate",_rect(1211.0,1545.0,1934.0,1773.0)],["dark",_rect(1208.0,-10.0,2060.0,2060.0)]] { out=out.append([r[0],_bounded(r[1])]) }
   out
}

;; Split a convex piece by a convex outline: [inside, [outside pieces]].
;; Each corner is [x,y,z,a,b]; a and b are the cutting plane's axes.
fn _carve(list box,list piece) list {
   mut f64 a0=1e9,b0=1e9,a1=-1e9,b1=-1e9
   for p in piece {
      def f64 a=float(p[3]),b=float(p[4])
      a0=low(a0,a) a1=high(a1,a) b0=low(b0,b) b1=high(b1,b)
   }
   if a0>=float(box[3]) || a1<=float(box[1]) || b0>=float(box[4]) || b1<=float(box[2]) { return [[],[piece]] }
   def poly=box[0]
   def f64 way=float(box[5])
   mut list held=piece,outs=[]
   for i in range(poly.len) {
      def p=poly[i],q=poly[(i+1)%poly.len]
      def f64 ea=(float(q[0])-float(p[0]))*way,eb=(float(q[1])-float(p[1]))*way
      def f64 size=1.0/sqrt(ea*ea+eb*eb)
      mut list inside=[],outside=[]
      for k in range(held.len) {
         def v=held[k],w=held[(k+1)%held.len]
         def f64 dv=(ea*(float(v[4])-float(p[1]))-eb*(float(v[3])-float(p[0])))*size,dw=(ea*(float(w[4])-float(p[1]))-eb*(float(w[3])-float(p[0])))*size
         if dv>=0.0 { inside=inside.append(v) }
         if dv<=0.0 { outside=outside.append(v) }
         if (dv>0.0 && dw<0.0) || (dv<0.0 && dw>0.0) {
            def f64 t=dv/(dv-dw)
            mut list cut=[]
            for j in range(5) { cut=cut.append(float(v[j])+t*(float(w[j])-float(v[j]))) }
            inside=inside.append(cut) outside=outside.append(cut)
         }
      }
      if inside.len<3 { return [[],[piece]] }
      if outside.len>=3 { outs=outs.append(outside) }
      held=inside
   }
   return [held,outs]
}

fn _lining(str group,list a,list b,list c,f64 deep=0.010) {
   ;; The source bodies are one sheet thick. Seen from the seats, or through
   ;; a window, they showed the inside of the paint; hang dark cloth there.
   def list n=_cross([float(b[0])-float(a[0]),float(b[1])-float(a[1]),float(b[2])-float(a[2])],[float(c[0])-float(a[0]),float(c[1])-float(a[1]),float(c[2])-float(a[2])])
   def f64 k= -deep/sqrt(_dot3(n,n)+1e-20)
   def f64 x=k*float(n[0]),y=k*float(n[1]),z=k*float(n[2])
   _into(group,CLOTH,0.072,0.075,0.085)
   _tri(float(a[0])+x,float(a[1])+y,float(a[2])+z,float(c[0])+x,float(c[1])+y,float(c[2])+z,float(b[0])+x,float(b[1])+y,float(b[2])+z)
}

fn _lay(list piece,str tag,str role) {
   mut f64 x=0.0,y=0.0,z=0.0
   for p in piece { x+=float(p[0]) y+=float(p[1]) z+=float(p[2]) }
   def f64 n=1.0/float(piece.len)
   x*=n y*=n z*=n
   def str side=x>0.0 ? "_l" : "_r"
   def str g=tag=="door" || tag=="mirror" ? tag+side : tag
   if role=="glass" {
      _into(tag=="door" ? "glass_door"+side : (abs(x)>0.55 ? "glass_quarter"+side : (z>0.0 ? "glass_front" : "glass_rear")),GLASS,0.28,0.37,0.45)
   } elif role=="tail" { _into("lamp_tail"+side,LAMP,0.94,0.028,0.018) }
   elif role=="signal" { _into("signal"+side,LAMP,1.0,0.45,0.0) }
   elif role=="reverse" { _into("reverse"+side,LAMP,0.96,0.90,0.90) }
   elif role=="head" { _into("lamp_head"+side,LAMP,0.95,0.97,1.0) }
   elif role=="fog" { _into("lamp_fog"+side,LAMP,1.0,0.84,0.18) }
   elif role=="plate" { _into(g,TRIM,0.70,0.72,0.70) }
   elif role=="mirror" { _into(g,METAL,0.72,0.77,0.80) }
   elif role=="grey" { _into(g,TRIM,0.15,0.155,0.17) }
   elif role=="dark" { _into(g,TRIM,0.045,0.048,0.055) }
   else { _body(g,false) }
   for k in range(1,piece.len-1) { _flat3(piece[0],piece[k],piece[k+1]) }
   if tag!="mirror" && tag!="wing" && role!="glass" && y>0.14 && z<0.80 {
      for k in range(1,piece.len-1) { _lining(g,piece[0],piece[k],piece[k+1],tag=="door" ? 0.004 : 0.010) }
   }
   if tag!="door" || role=="glass" { return }
   ;; The source doors are one sheet thick: give them an inner card.
   def f64 inset=x>0.0 ? -0.028 : 0.028
   _into(g,CLOTH,0.060,0.062,0.070)
   for k in range(1,piece.len-1) {
      mut list back=[]
      for v in [piece[0],piece[k+1],piece[k]] { back=back.append([float(v[0])+inset,v[1],v[2]]) }
      _flat3(back[0],back[1],back[2])
      ;; And its outer side, seen down through the window slot.
      def f64 near=0.86*inset
      _flat3([float(piece[0][0])+near,piece[0][1],piece[0][2]],[float(piece[k][0])+near,piece[k][1],piece[k][2]],[float(piece[k+1][0])+near,piece[k+1][1],piece[k+1][2]])
   }
}

def f64 PLATE_S=0.0
def f64 PLATE_H=1.0
def f64 PLATE_SZ= -2.196
def f64 PLATE_HZ= -1.904

fn _number(list p,f64 lean) {
   ;; The white plate and its marks, without a carrier.
   _into("bumper_r",TRIM,0.80,0.81,0.78)
   _tilted(0.0,p[1],p[2],0.460,0.108,0.010,lean,0.004)
   _into("bumper_r",TRIM,0.05,0.09,0.20)
   for i in range(6) { _tilted((float(i)-2.5)*0.062+(i>2 ? -0.012 : 0.012),p[1],float(p[2])-0.0055,0.034,0.056,0.003,lean,0.001) }
}

fn _plate(f64 which) {
   ;; A number plate on a dark carrier: height, place and lean by body.
   def bool h=which>0.5
   def f64 y=h ? 0.665 : 0.478,z=h ? PLATE_HZ : PLATE_SZ,lean=h ? 0.05 : 0.06
   _into("bumper_r",TRIM,0.045,0.048,0.055)
   _tilted(0.0,y,z,h ? 0.640 : 0.540,h ? 0.186 : 0.150,0.020,lean,0.006)
   _number([0.0,y,z-0.0105],lean)
}

;; The part of a piece inside a box [x0,x1,y0,y1,z0,z1], and what is left.
fn _boxcut(list box,list piece) list {
   mut list held=piece,outs=[]
   for side in range(6) {
      def int axis=int(side/2)
      def f64 way=side%2==0 ? 1.0 : -1.0,at=float(box[side])
      mut list inside=[],outside=[]
      for k in range(held.len) {
         def list v=held[k]
         def list w=held[(k+1)%held.len]
         def f64 dv=way*(float(v[axis])-at),dw=way*(float(w[axis])-at)
         if dv>=0.0 { inside=inside.append(v) }
         if dv<=0.0 { outside=outside.append(v) }
         if (dv>0.0 && dw<0.0) || (dv<0.0 && dw>0.0) {
            def f64 t=dv/(dv-dw)
            mut list cut=[]
            for j in range(5) { cut=cut.append(float(v[j])+t*(float(w[j])-float(v[j]))) }
            inside=inside.append(cut) outside=outside.append(cut)
         }
      }
      if inside.len<3 { return [[],[piece]] }
      if outside.len>=3 { outs=outs.append(outside) }
      held=inside
   }
   return [held,outs]
}

;; Panels that can come off an imported body, by height above the road. The
;; last value asks for faces that look up.
fn _panels(bool sports) list {
   if sports { return [["bumper_f",[-2.0,2.0,-1.0,HEIGHT+0.13,1.80,9.0],0.0],["bumper_r",[-2.0,2.0,-1.0,HEIGHT+0.20,-9.0,-1.56],0.0],["bonnet",[-0.55,0.55,HEIGHT+0.36,9.0,0.62,1.64],0.45]] }
   return [["bumper_f",[-2.0,2.0,-1.0,HEIGHT+0.135,1.76,9.0],0.0],["bumper_r",[-2.0,2.0,-1.0,HEIGHT+0.165,-9.0,-1.58],0.0],["bonnet",[-0.70,0.70,HEIGHT+0.33,9.0,0.82,1.86],0.45]]
}

;; What the panels cover, the same for every closed body: a tub with floor,
;; bulkhead and footwells, an engine under the bonnet, a radiator and beams.
fn _tub(f64 door,f64 nose,f64 tail) {
   def f64 keep=_cell
   _cell=1.0
   _into("cabin",TRIM,0.050,0.052,0.058,true)
   _quad([0.0,0.262,-0.76],[0.0,0.262,0.88],[0.74,0.262,0.88],[0.74,0.262,-0.76])
   _quad([0.0,0.262,-1.10],[0.0,0.262,-0.76],[0.54,0.262,-0.76],[0.54,0.262,-1.10])
   _quad([0.0,0.262,0.88],[0.0,0.88,0.88],[0.74,0.88,0.88],[0.74,0.262,0.88])
   _quad([0.74,0.262,-0.76],[0.74,0.80,-0.76],[0.0,0.80,-0.76],[0.0,0.262,-0.76])
   _quad([0.0,0.262,-0.766],[0.0,0.80,-0.766],[0.74,0.80,-0.766],[0.74,0.262,-0.766])
   _quad([0.735,0.262,door],[0.735,0.262,0.88],[0.735,0.88,0.88],[0.735,0.88,door])
   _into("cabin",TRIM,0.050,0.052,0.058,false)
   _box(0.0,0.325,0.05,0.20,0.14,1.62,0.03)
   ;; A rubber mat and a foot rest for each side.
   _into("cabin",CLOTH,0.030,0.031,0.034,true)
   _box(0.385,0.268,0.42,0.50,0.012,0.66,0.004)
   _tilted(0.385,0.345,0.80,0.46,0.16,0.020,0.65,0.006)
   ;; Engine bay: a dark floor and walls, block, cam cover, intake, belts.
   _into("frame",TRIM,0.040,0.042,0.047,true)
   _quad([0.0,0.30,0.90],[0.0,0.30,nose-0.20],[0.44,0.30,nose-0.20],[0.44,0.30,0.90])
   _quad([0.44,0.30,0.90],[0.44,0.30,nose-0.20],[0.44,0.70,nose-0.20],[0.44,0.74,0.90])
   _into("frame",METAL,0.36,0.37,0.39,false)
   _box(0.0,0.47,1.22,0.34,0.26,0.50,0.02)
   _into("frame",ALLOY,0.62,0.09,0.035,false)
   _box(0.0,0.640,1.22,0.25,0.085,0.46,0.018)
   _into("frame",METAL,0.66,0.67,0.69,false)
   for i in range(4) { _tube([0.12,0.610,1.05+0.115*float(i)],[0.27,0.585,1.05+0.115*float(i)],0.021,10) }
   _tube([0.285,0.585,1.00],[0.285,0.585,1.46],0.036,12)
   _tube([-0.17,0.52,1.40],[-0.30,0.40,1.10],0.030,10)
   _into("frame",TRIM,0.085,0.09,0.10,false)
   _box(-0.31,0.555,1.06,0.17,0.17,0.24,0.012)
   _lathe([0.0,0.45,1.47],[0.0,0.0,1.0],[[0.0,0.075],[0.035,0.075],[0.035,0.0]],20) _lathe([0.10,0.56,1.47],[0.0,0.0,1.0],[[0.0,0.045],[0.030,0.045],[0.030,0.0]],16)
   ;; Radiator behind the nose, a beam at each end.
   _box(0.0,0.455,nose-0.24,0.70,0.32,0.045,0.008)
   _into("frame",METAL,0.52,0.53,0.55,false)
   for i in range(9) { _box(0.0,0.320+0.034*float(i),nose-0.214,0.64,0.010,0.010,0.002) }
   _into("frame",METAL,0.44,0.45,0.48,false)
   _box(0.0,0.440,nose-0.125,1.22,0.090,0.055,0.012) _box(0.0,0.450,tail+0.125,1.22,0.090,0.055,0.012)
   _into("frame",TRIM,0.05,0.052,0.058,true)
   _box(0.42,0.440,nose-0.30,0.085,0.10,0.34,0.012) _box(0.42,0.450,tail+0.30,0.085,0.10,0.34,0.012)
   _box(0.0,0.480,tail+0.42,1.10,0.38,0.030,0.006)
   _cell=keep
}

fn _shell_glb(int shell) bool {
   def bool sports=shell==2
   def model=compose.open_model(path_resolve_repo_asset(sports ? "tmp/models/mazda_rx7_stylised.glb" : "tmp/models/low-poly_toyota_ae-86_trueno.glb"))
   if !model.get("ok",false) || !is_bytes(model.get("bin",nil)) { return false }
   def ptr data=model["bin"]
   def roles=sports ? {"Low Poly Rx7_Material #6_0":"dark","Low Poly Rx7_Material #8_0":"grey","Low Poly Rx7_Material #7_0":"dark",
      "Low Poly Rx7_Material #9_0":"paint","Low Poly Rx7_02 - Default_0":"paint","Low Poly Rx7_Material #17_0":"dark","Low Poly Rx7_Material #1_0":"tail",
      "Low Poly Rx7_Material #3_0":"glass","Low Poly Rx7_Material #4_0":"glass","Low Poly Rx7_Material #5_0":"glass",
      "Low Poly Rx7_Material #2_0":"signal","Low Poly Rx7_Material #14_0":"dark","Low Poly Rx7_Material #0_0":"grey"} : {"Object_0":"paint"}
   ;; Model units to metres on the road. Both models lie nose along x.
   def f64 sx=sports ? -0.0078 : 1.4738,ox=sports ? -0.78541 : 0.0
   def f64 sy=sports ? 0.0078 : -1.5561,oy=sports ? 0.3606 : 0.620
   def f64 sz=sports ? 0.0078 : 1.3551,oz=sports ? 1.4061 : 0.120
   def doors=sports ? _sports_doors() : _hatch_doors(),regions=sports ? _sports_regions() : _hatch_regions()
   mut int solid=0
   for mesh in model["doc"].get("meshes",[]) {
      def str base=to_str(roles.get(mesh.get("name",""),""))
      if base=="" { continue }
      for prim in mesh["primitives"] {
         def pos=_stream(model,int(prim["attributes"].get("POSITION",-1)),3),idx=_stream(model,int(prim.get("indices",-1)),1)
         def uv=sports ? pos : _stream(model,int(prim["attributes"].get("TEXCOORD_0",-1)),2)
         if pos.len!=3 || idx.len!=3 || uv.len!=3 || int(idx[2])%3!=0 || int(uv[2])!=int(pos[2]) { return false }
         mut int i=0
         while i<int(idx[2]) {
            mut list tri=[]
            mut f64 cx=0.0,cy=0.0,cz=0.0
            mut int tyre=0,glassy=0
            for j in range(3) {
               ;; The hatch is mirrored on the way in, so its corners run backwards.
               def int k=int(load32(data,int(idx[0])+(i+(sports ? j : (3-j)%3))*int(idx[1])))
               if k<0 || k>=int(pos[2]) { return false }
               def int a=int(pos[0])+k*int(pos[1]),t=int(uv[0])+k*int(uv[1])
               def f64 x=ox+sx*load32_f32(data,a+8),y=oy+sy*load32_f32(data,a+4),z=oz+sz*load32_f32(data,a)
               tri=tri.append([x,y,z,sports ? z : 2048.0*load32_f32(data,t),sports ? y : 2048.0*load32_f32(data,t+4)])
               cx+=x/3.0 cy+=y/3.0 cz+=z/3.0
               if sports {
                  ;; The live wheels and axles replace the posed ones.
                  def f64 dy=y-0.330,fore=z-1.423,aft=z+1.146
                  if dy*dy+low(fore*fore,aft*aft)<0.140 { tyre+=1 }
                  if abs(x)>0.60 && y>0.745 && y<0.985 && z>0.31 && z<0.52 { glassy+=1 }
               }
            }
            i+=3
            if tyre==3 { continue }
            ;; The block that stood in for a mirror on the hatch.
            if !sports && abs(cz-0.612)<0.030 && abs(cx)>0.765 && cy>0.925 && cy<1.062 { continue }
            solid+=1
            mut str tag="shell",role=base
            if sports {
               ;; Its flat mirrors give way to the shared ones.
               if glassy==3 { continue }
               ;; Tailpipes are bare inside, not painted.
               if base=="paint" && cz< -1.62 && cy<0.335 && cx< -0.34 && cx> -0.56 { role="dark" }
               if cz< -1.60 && cy>0.955 && base!="glass" { tag="wing" }
               if base=="tail" && cz> -1.0 { continue }
               if base=="tail" { role=cy<0.60 ? "reverse" : "dark" }
            }
            mut list open=[[tri,tag]]
            if tag=="shell" && abs(cx)>0.45 {
               for door in doors {
                  mut list next=[]
                  for o in open {
                     if o[1]=="door" { next=next.append(o) continue }
                     def cut=_carve(door,o[0])
                     if cut[0].len>0 { next=next.append([cut[0],"door"]) }
                     for rest in cut[1] { next=next.append([rest,"shell"]) }
                  }
                  open=next
               }
            }
            if tag=="shell" && base!="glass" && base!="tail" && base!="signal" && base!="head" {
               def list e=tri[0]
               def list f=tri[1]
               def list g=tri[2]
               def list n=_cross([float(f[0])-float(e[0]),float(f[1])-float(e[1]),float(f[2])-float(e[2])],[float(g[0])-float(e[0]),float(g[1])-float(e[1]),float(g[2])-float(e[2])])
               def f64 up=float(n[1])/sqrt(_dot3(n,n)+1e-20)
               for panel in _panels(sports) {
                  if up<float(panel[2]) && float(panel[2])>0.0 { continue }
                  mut list next=[]
                  for o in open {
                     if o[1]!="shell" { next=next.append(o) continue }
                     def cut=_boxcut(panel[1],o[0])
                     if cut[0].len>0 { next=next.append([cut[0],panel[0]]) }
                     for rest in cut[1] { next=next.append([rest,"shell"]) }
                  }
                  open=next
               }
            }
            for o in open {
               mut list left=[o[0]]
               if role=="paint" && (!sports || o[1]=="door") {
                  for region in regions {
                     mut list next=[]
                     for piece in left {
                        def cut=_carve(region[1],piece)
                        if cut[0].len>0 { _lay(cut[0],o[1],region[0]) }
                        for rest in cut[1] { next=next.append(rest) }
                     }
                     left=next
                     if left.len==0 { break }
                  }
               }
               for piece in left { _lay(piece,o[1],role) }
            }
            if _count>CAP-130000 { return false }
         }
      }
   }
   if solid<500 { return false }
   if sports {
      _mirrors(0.775,HEIGHT+0.440,0.430)
      _plate(PLATE_S)
      ;; Wide pop-up headlamps and two round lamps a side
      ;; behind, all square to the panels they sit in.
      _popup(0.5415,0.664,2.030,0.320,0.150,0.36,0.051)
      _pane_lamp("bumper_f","signal_l",[0.535,0.372,2.112],[0.24,0.0,0.97],0.150,0.050,[1.0,0.42,0.01],3)
      _bulb("bumper_r","lamp_tail_l",[0.5245,0.8380,-2.053],[0.22,0.25,-0.94],0.052,0.92,0.03,0.018)
      _bulb("bumper_r","lamp_tail_l",[0.6920,0.8090,-1.957],[0.53,0.32,-0.79],0.049,0.92,0.03,0.018)
   } else {
      ;; Raised lamps over the outlines on the bonnet, and the tailpipe.
      _popup(0.585,0.695,2.055,0.285,0.132,0.30,0.046)
      ;; Lenses in the bumper, and the clusters behind.
      _pane_lamp("bumper_f","signal_l",[0.584,0.518,2.2255],[0.09,0.0,1.0],0.142,0.058,[1.0,0.42,0.01],3)
      _pane_lamp("bumper_f","lamp_fog_l",[0.466,0.518,2.2355],[0.09,0.0,1.0],0.066,0.058,[0.90,0.92,0.95],3)
      _pane_lamp("bumper_f","lamp_fog_l",[0.530,0.301,2.1690],[0.05,-0.12,0.99],0.186,0.042,[0.98,0.80,0.24],2)
      _pane_lamp("shell","lamp_tail_l",[0.553,0.7265,-1.8600],[0.14,0.11,-0.98],0.318,0.068,[0.90,0.028,0.018],3)
      _spot("signal_l",[0.775,0.690,-1.795],[0.50,0.14,-0.86],0.05,"shell")
      _pane_lamp("shell","reverse_l",[0.553,0.6475,-1.8690],[0.14,0.11,-0.98],0.116,0.062,[0.84,0.87,0.92],3)
      _pane_lamp("shell","lamp_tail_l",[0.440,0.6475,-1.8850],[0.14,0.11,-0.98],0.086,0.062,[0.70,0.022,0.014],3)
      _pane_lamp("shell","lamp_tail_l",[0.665,0.6475,-1.8530],[0.14,0.11,-0.98],0.086,0.062,[0.70,0.022,0.014],3)
      _into("shell",METAL,0.42,0.44,0.46)
      _tube([0.42,0.265,-1.55],[0.42,0.257,-1.860],0.026,18)
      _into("shell",METAL,0.62,0.63,0.66)
      _lathe([0.42,0.257,-1.855],[0.0,0.0,-1.0],[[-0.01,0.026],[0.0,0.036],[0.058,0.038],[0.064,0.034],[0.060,0.030]],22)
      _into("shell",TRIM,0.012,0.012,0.013)
      _lathe([0.42,0.257,-1.855],[0.0,0.0,-1.0],[[0.060,0.030],[-0.02,0.028],[-0.02,0.0]],22)
      _plate(PLATE_H)
      _mirrors(0.762,HEIGHT+0.520,0.600)
   }
   true
}

;; Without its source file a shell is the generated body, reshaped: the
;; front axle moves out ahead of the cabin and the roof line changes.
fn _reshape_point(list p,int at,bool sports) {
   def f64 fore=sports ? 0.283 : 0.264,aft=sports ? 0.074 : 0.249
   mut f64 x=float(p[at]),h=float(p[at+1])+HEIGHT,z=float(p[at+2])
   def f64 start=0.65+0.09*low(1.0,high(0.0,(h-0.80)/0.13))
   z+=fore*low(1.0,high(0.0,(z-start)/0.11))+aft*low(1.0,high(0.0,(-0.42-z)/0.42))
   if h>0.96 {
      def f64 up=h-0.96
      if sports { h=0.96+0.87*up }
      else { h=0.96+1.05*up z-=0.95*up*low(1.0,high(0.0,(-0.30-z)/0.30)) }
   }
   if sports {
      def f64 nose=high(0.0,z-1.45),tail=high(0.0,-1.35-z)
      h-=0.11*nose*nose*low(1.0,high(0.0,(h-0.30)/0.40))
      x*=1.0-0.17*nose*nose-0.14*tail*tail
   }
   p[at]=x p[at+1]=h-HEIGHT p[at+2]=z
}

fn _reshape(int from) {
   def p=[0.0,0.0,0.0]
   for t in range(from,_count) {
      for k in range(3) {
         def int o=t*REC+3*k
         for j in range(3) { p[j]=read_f(_soup,o+j) }
         _reshape_point(p,0,_shell==2)
         for j in range(3) { write_f(_soup,o+j,float(p[j])) }
      }
   }
   if from==0 {
      for spot in _spots { _reshape_point(spot,1,_shell==2) }
   }
}

;; Long-travel trail bike. The front wheel spins inside the steered
;; fork. The bars and rider share the same steering axis.
fn _spoked(str g,f64 z,f64 width) {
   def list hub=[0.0,-0.175,z],axis=[1.0,0.0,0.0]
   _into(g,RUBBER,0.037,0.040,0.049)
   _lathe(hub,axis,[[-width,0.265],[-width,0.307],[-width*0.68,0.335],[0.0,0.345],[width*0.68,0.335],[width,0.307],[width,0.265],[-width,0.265]],40)
   _into(g,ALLOY,0.23,0.26,0.29)
   _lathe(hub,axis,[[-0.038,0.249],[-0.043,0.275],[0.043,0.275],[0.038,0.249],[-0.038,0.249]],40)
   _lathe(hub,axis,[[-0.075,0.0],[-0.075,0.047],[0.075,0.047],[0.075,0.0]],16)
   _into(g,METAL,0.65,0.67,0.64)
   _lathe(hub,axis,[[0.047,0.073],[0.047,0.119],[0.054,0.119],[0.054,0.073],[0.047,0.073]],28)
   for i in range(24) {
      def f64 a=float(i)*6.283185307/24.0,s=i%2==0 ? 1.0 : -1.0,b=a+s*0.42
      _tube([0.041*s,-0.175+0.036*cos(b),z+0.036*sin(b)],[0.013*s,-0.175+0.254*cos(a),z+0.254*sin(a)],0.004,5)
   }
}

fn _fairing(list stations) {
   ;; Cross sections run from a narrow keel to the shoulders of the tank.
   mut list rows=[]
   for s in stations {
      def f64 z=float(s[0]),y=float(s[1]),w=float(s[2]),h=float(s[3])
      mut list row=[]
      for p in [[0.0,-1.0],[0.78,-0.8],[1.0,0.20],[0.65,0.94],[0.0,1.0],[-0.65,0.94],[-1.0,0.20],[-0.78,-0.8],[0.0,-1.0]] {
         row=row.append([w*float(p[0]),y+h*float(p[1]),z])
      }
      rows=rows.append(row)
   }
   _closed(rows)
}

fn _moto() {
   ;; A spring-loaded stand with a broad foot on the left of the frame.
   _into("stand",METAL,0.24,0.265,0.29)
   _tube([0.128,-0.127,-0.196],[0.337,-0.453,-0.215],0.017,10)
   _box(0.337,-0.454,-0.215,0.076,0.019,0.104)
   _dark("shell",false)
   _tube([0.097,-0.127,-0.196],[0.155,-0.127,-0.196],0.032,12)
   _spoked("moto_f",0.73,0.058) _spoked("moto_r",-0.73,0.083)
   _into("shell",METAL,0.29,0.32,0.35,true)
   _tube([0.108,-0.175,-0.73],[0.095,-0.08,-0.13],0.032)
   _hoop([[0.08,0.34,0.34],[0.113,-0.172,0.15],[0.112,-0.185,-0.18],[0.106,0.25,-0.36]],0.024,8)
   _tube([0.104,-0.11,-0.15],[0.092,0.31,-0.61],0.016)
   _tube([0.10,-0.14,-0.14],[0.225,-0.14,-0.14],0.018)
   _into("shell",METAL,0.16,0.175,0.19)
   _box(0.0,-0.024,-0.02,0.252,0.265,0.335,0.065)
   for i in range(6) { _tilted(0.0,0.070+float(i)*0.024,0.062,0.258,0.014,0.210,0.13,0.003) }
   ;; Cast clutch and ignition covers with recessed hubs and hex fasteners.
   _into("shell",ALLOY,0.32,0.353,0.379,true)
   _lathe([0.112,-0.042,-0.05],[1.0,0.0,0.0],[[0.0,0.113],[0.024,0.113],[0.029,0.096],[0.043,0.090],[0.048,0.072],[0.048,0.052],[0.042,0.047],[0.042,0.0]],16)
   _into("shell",METAL,0.64,0.657,0.67,true)
   for i in range(8) {
      def f64 a=float(i)*0.78539816,y= -0.042+0.103*cos(a),z= -0.050+0.103*sin(a)
      _tube([0.135,y,z],[0.144,y,z],0.007,6)
   }
   ;; Chain on the opposite side to the silencer. The driven sprocket
   ;; spins with the wheel, the chain runs stay on the swingarm.
   _into("moto_r",METAL,0.44,0.43,0.38)
   _lathe([-0.105,-0.175,-0.73],[1.0,0.0,0.0],[[-0.009,0.084],[-0.009,0.111],[0.009,0.111],[0.009,0.084],[-0.009,0.084]],24)
   for i in range(6) {
      def f64 a=float(i)*1.04719755
      _tube([-0.066,-0.175,-0.73],[-0.105,-0.175+0.094*cos(a),-0.73+0.094*sin(a)],0.011,6)
   }
   _dark("shell",false)
   _tube([-0.105,-0.061,-0.73],[-0.105,-0.043,-0.171],0.011,6)
   _tube([-0.105,-0.285,-0.73],[-0.105,-0.143,-0.171],0.011,6)
   _into("shell",METAL,0.38,0.40,0.41)
   _tilted(-0.109,-0.033,-0.431,0.044,0.014,0.513,-0.037,0.004)
   _into("shell",ALLOY,0.43,0.46,0.49)
   _hoop([[0.0,0.12,0.14],[0.110,-0.05,0.23],[0.166,-0.12,-0.03],[0.17,0.19,-0.49],[0.17,0.29,-0.80]],0.028,10)
   _tube([0.17,0.175,-0.46],[0.17,0.303,-0.83],0.062,14)
   _dark("shell",false) _tube([0.17,0.301,-0.83],[0.17,0.315,-0.87],0.032)
   _body("shell",false)
   _fairing([[-0.31,0.27,0.0,0.0],[-0.08,0.26,0.115,0.056],[0.19,0.305,0.177,0.154],[0.34,0.315,0.127,0.127],[0.435,0.39,0.0,0.0]])
   _fairing([[-1.04,0.453,0.0,0.0],[-0.96,0.442,0.092,0.019],[-0.46,0.335,0.129,0.048],[-0.27,0.285,0.0,0.0]])
   _into("shell",TRIM,0.92,0.93,0.88)
   _fairing([[-0.735,0.38,0.0,0.0],[-0.48,0.29,0.128,0.074],[-0.205,0.223,0.133,0.081],[-0.11,0.276,0.0,0.0]])
   _into("shell",CLOTH,0.046,0.049,0.055)
   _fairing([[-0.74,0.405,0.0,0.0],[-0.57,0.39,0.111,0.049],[-0.25,0.319,0.119,0.045],[-0.055,0.321,0.102,0.043],[0.15,0.45,0.0,0.0]])
   ;; Tank shrouds taper down over the radiators. Leave the engine exposed.
   _body("shell")
   _skin([[[0.123,0.357,-0.134],[0.169,0.423,0.155],[0.14,0.418,0.365]],
         [[0.119,0.282,-0.099],[0.182,0.232,0.167],[0.123,0.096,0.288]]],true)
   _into("shell",TRIM,0.075,0.086,0.095,true)
   for k in range(3) { _tilted(0.15,0.143+float(k)*0.028,0.195,0.030,0.012,0.125,-0.36,0.004) }
   _dark("fork")
   _tube([0.202,0.609,0.36],[0.359,0.612,0.339],0.024,12)
   _tube([0.217,0.594,0.376],[0.345,0.607,0.413],0.007,8)
   _into("fork",ALLOY,0.76,0.53,0.19,true)
   _tube([0.091,-0.175,0.73],[0.091,0.545,0.414],0.025,12)
   _dark("fork") _tube([0.091,-0.175,0.73],[0.091,0.127,0.598],0.031,12)
   _tube([0.0,0.526,0.416],[0.21,0.615,0.365],0.016)
   _tube([0.20,0.612,0.365],[0.36,0.615,0.34],0.022)
   _body("fork",false)
   _fairing([[0.39,0.2,0.0,0.0],[0.55,0.26,0.096,0.04],[0.77,0.28,0.09,0.024],[1.03,0.226,0.082,0.02],[1.09,0.22,0.0,0.0]])
   _tilted(0.0,0.427,0.52,0.235,0.254,0.097,-0.32,0.032)
   _spot("lamp_head_l",[0.0,0.424,0.568],[0.0,0.0,1.0],0.076,"fork")
   _into("lamp_head_l",LAMP,0.91,0.97,1.0) _tilted(0.0,0.424,0.568,0.171,0.116,0.02,-0.32,0.009)
   ;; Fit the lens just below the rear fairing, with the emitter on its face.
   _dark("shell",false)
   _tilted(0.0,0.408,-0.952,0.139,0.049,0.071,0.14)
   _spot("lamp_tail_l",[0.0,0.409,-0.998],[0.0,0.1395,-0.9902],0.045,"shell")
   _into("lamp_tail_l",LAMP,0.94,0.068,0.02) _tilted(0.0,0.405,-0.969,0.118,0.034,0.059,0.14)
}

fn build(int shell=0,int parked= -1) list {
   "Every mesh of the car in one of SHELLS. Release the lists' buffers with release."
   _shell=shell<0 || shell>=SHELLS().len ? 1 : shell
   _soup=f64buf_new(CAP*REC)
   _count=0 _parts=[] _panes={} _spots=[] _table=_stations()
   _cell=0.10
   if _shell==8 {
      _drop=0.0 _cell=9.0 _model=false
      _moto()
   } else {
      def bool bare=cage(_shell)
      _drop=_shell==1 ? 0.0 : HEIGHT
      _model=!bare && !cmn.env_truthy("NY_VEHICLE_GENERATED") && (_shell==1 ? _body_glb() : _shell_glb(_shell))
      if !bare && !_model { _count=0 _parts=[] _spots=[] }
      def bool reshaped=!bare && _shell>1 && !_model
      _drop=HEIGHT _cell=0.10
      if bare {
         if _shell==6 {
            _drop=0.0
            _dark("frame",false)
            _box(0.0,-0.212,0.0,1.842,0.051,1.501,0.015)
            _body("frame",false)
            _hoop([[-0.674,-0.18,-0.54],[-0.57,0.805,-0.54],[-0.443,0.932,-0.54],[0.443,0.932,-0.54],[0.57,0.805,-0.54],[0.674,-0.18,-0.54]],0.039,12)
            _dark("frame")
            _tube([0.548,0.806,-0.54],[0.442,0.368,-1.411],0.026)
            _engine()
         } else { _spaceframe() _plumbing() }
         _gates()
         if _shell>=4 { _coachwork(_shell) }
      }
      elif !_model { _front() _bumpers() _doors() _tail() _cabin() _wing() }
      if reshaped { _reshape(0) }
      _drop=0.0 _cell=9.0
      _running_gear()
      _drop=HEIGHT
      def int inside=_count
      _inside(bare || _model)
      if _model && _shell>1 { if _shell==2 { _tub(0.60,2.26,-2.17) } else { _tub(0.80,2.22,-1.94) } }
      if reshaped { _reshape(inside) }
      if _model { _into("cabin",TRIM,0.06,0.069,0.08) _box(0.0,0.232,-0.05,1.42,0.03,1.65) }
      _controls()
      if parked>=0 { _pit_wheel(parked) } else { _wheels() }
   }
   mut list out=[]
   for i in range(_parts.len) {
      def part=_weld(i)
      if part.len>0 {
         out=out.append(part)
         if int(part["finish"])==GLASS { _keep_pane(part) }
      }
   }
   free(_soup)
   _soup=0 _table=[]
   out
}

fn hold() list { "What the module remembers of the last body, for a caller with several." [_shell,_model,_spots,_panes] }

fn resume(list was) {
   "Make a held body the current one again."
   if was.len!=4 { return }
   _shell=int(was[0]) _model=bool(was[1]) _spots=was[2] _panes=was[3]
}

fn adopt(int shell,bool model,list spots,list parts) {
   "Take a body that was built before and read back."
   _shell=shell<0 || shell>=SHELLS().len ? 1 : shell
   _model=model _spots=spots _panes={}
   for part in parts { if int(part["finish"])==GLASS { _keep_pane(part) } }
}

fn release(list parts) {
   for p in parts { for k in ["pos","nor","idx","col"] { def ptr q=p.get(k,0) if q { free(q) } } }
}
