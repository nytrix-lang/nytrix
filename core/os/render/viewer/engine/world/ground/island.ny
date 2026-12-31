;; Shape of the island and what stands on it, for collision, footsteps and
;; camera work. etc/assets/shaders/isle.glsl draws the same surface: both use
;; one integer hash, so a boulder on screen is a boulder underfoot.
module core.os.render.viewer.engine.world.ground.island(shore,far_mask,props,props_rows,lattice_row,lattice_column,sea,water,DEPTH,COURSE_DX,COURSE_DZ,LAB_DX,LAB_DZ,LAB_BASE_Z,MOVES_DX,MOVES_DZ,LAB_POOL_X,LAB_POOL_Z,LAB_POOL_HX,LAB_POOL_HZ,LAB_POOL_LEVEL,halls,set_halls,plots,bunker,outside,massif,coast,ground,surface,tree,tree_base,trunk,boulder,mesh)
use core
use core.os.render.viewer.graphics.geometry.relief as relief
use core.os.render.viewer.engine.world.exhibits.plan as plan
use core.math (sin,cos,sqrt,abs,exp)

def f64 sea= -2.35
def f64 _cell=8.0
def f64 _west= -184.0
def f64 _north= -84.0
def int _columns=34

fn _hash(int x,int z,int salt) f64 {
   mut int h=((x&0xffffffff)*0x27d4eb2d+(z&0xffffffff)*0x165667b1+salt*0x9e3779b9)&0xffffffff
   h=h^(h>>15)
   h=(h*0x5ebca6b+((h&31)<<31))&0xffffffff
   h=h^(h>>13)
   h=(h*0x42b2ae35+((h&1)<<31))&0xffffffff
   h=h^(h>>16)
   float(h>>8)/16777216.0
}

fn _step(f64 a,f64 b,f64 x) f64 {
   def f64 t=x<=a ? 0.0 : (x>=b ? 1.0 : (x-a)/(b-a))
   t*t*(3.0-2.0*t)
}

fn _floor(f64 x) int {
   def int i=int(x)
   float(i)>x ? i-1 : i
}

mut f64 _slope_x=0.0
mut f64 _slope_z=0.0

fn _lattice(f64 x,f64 z,int salt) f64 {
   ;; Value; the slope is left in _slope_x and _slope_z.
   def int i=_floor(x),j=_floor(z)
   def f64 f=x-float(i),g=z-float(j)
   def f64 u=f*f*(3.0-2.0*f),v=g*g*(3.0-2.0*g)
   def f64 a=_hash(i,j,salt),b=_hash(i+1,j,salt),c=_hash(i,j+1,salt),d=_hash(i+1,j+1,salt)
   def f64 q=a-b-c+d
   _slope_x=6.0*f*(1.0-f)*(b-a+q*v)
   _slope_z=6.0*g*(1.0-g)*(c-a+q*u)
   a+(b-a)*u+(c-a)*v+q*u*v
}

fn _box(f64 x,f64 z,f64 cx,f64 cz,f64 hx,f64 hz) f64 {
   def f64 a=abs(x-cx)-hx,b=abs(z-cz)-hz
   def f64 u=a>0.0 ? a : 0.0,v=b>0.0 ? b : 0.0,inner=a>b ? a : b
   sqrt(u*u+v*v)+(inner<0.0 ? inner : 0.0)
}

fn plots(f64 x,f64 z) f64 {
   "No plots remain on the meadow. Keep the public distance query allocation-free."
   1000000.0
}

;; The training bunker sits this far under the meadow (design.ny _bunker,
;; isle.glsl hall/bunker). Engine positions inside it add DEPTH to y.
def f64 DEPTH= -12.6

;; The halls (the museum hall with its rendering and physics exhibits,
;; and Training: drill yard, firing range, field lab, vault, with the
;; climbing course in Basics) are built only in the lab (museum:lab), on its
;; floor at y 0: nothing is buried any more, and the terrain scene
;; (museum:park) is the island alone. Hall modules spawn nothing while
;; this is off; the play hook sets it when the scene becomes active.
mut bool _halls=false

fn set_halls(bool on) { _halls=on }

fn halls() bool { _halls }

;; The climbing course was laid out over the beach (x -1..17, z 55..122);
;; it now runs in the east half of Basics, moved by this much.
def f64 COURSE_DX=37.5
def f64 COURSE_DZ= -139.0

;; The Field Lab moved from the museum hall into the training hall's
;; north-east corner (design._workyard): add these to its old positions.
def f64 LAB_DX=43.0
def f64 LAB_DZ= -9.0

;; Public aliases for existing station scripts. The lab plan owns the dimensions.
def f64 LAB_BASE_Z=plan.LAB_BASE_Z
def f64 MOVES_DX=plan.MOVES_DX
def f64 MOVES_DZ=plan.MOVES_DZ
def f64 LAB_POOL_X=plan.LAB_POOL_X
def f64 LAB_POOL_Z=plan.LAB_POOL_Z
def f64 LAB_POOL_HX=plan.LAB_POOL_HX
def f64 LAB_POOL_HZ=plan.LAB_POOL_HZ
def f64 LAB_POOL_LEVEL=plan.LAB_POOL_LEVEL

fn bunker(f64 x,f64 z) f64 {
   "Distance to the buried halls (museum, training, course)."
   def f64 a=_box(x,z,-4.0,21.5,40.0,36.5),b=_box(x,z,59.0,1.0,23.0,38.0)
   def f64 e=_box(x,z,91.0,-1.5,11.0,35.5)
   mut f64 m=a<b ? a : b
   if e<m { m=e }
   m
}

fn water(f64 x,f64 y,f64 z) f64 {
   "The island has no buried rooms. The lab tank is a separate surface."
   sea
}

fn outside(f64 x,f64 z) f64 {
   "Distance to the nearest built edge; negative inside."
   def f64 a=plots(x,z),b=bunker(x,z)
   a<b ? a : b
}

fn _massif_island(f64 x,f64 z) f64 {
   def f64 a=(x+112.0)/60.0,b=(z-24.0)/78.0,r=a*a+b*b
   if r>1.4 { return 0.0 }
   1.0-_step(0.10,1.0,sqrt(r)+0.34*(_lattice(x*0.028,z*0.028,11)-0.5))
}

fn _ridge(f64 x,f64 z,int octaves) f64 {
   mut f64 a=0.0,b=0.55,dx=0.0,dz=0.0,px=x*0.0235,pz=z*0.0235
   for i in range(octaves) {
      def f64 n=_lattice(px,pz,20+i)
      dx+=_slope_x*0.72 dz+=_slope_z*0.72
      a+=b*n/(1.0+dx*dx+dz*dz)
      b*=0.5
      def f64 qx=1.6*px-1.2*pz
      pz=1.2*px+1.6*pz
      px=qx
   }
   a
}

fn _coast_island(f64 x,f64 z,f64 o,f64 m) f64 {
   (o>0.0 ? o : 0.0)+_wobble(x,z)-80.0*m
}

fn _wobble(f64 x,f64 z) f64 { 6.0*sin(x*0.047+0.8)*cos(z*0.039+0.3)+3.5*sin(x*0.093-z*0.071) }

;; Blend from the home island to its three neighbours (isle.glsl).
fn far_mask(f64 x,f64 z) f64 {
   "0 within 330 m of the island's centre, 1 beyond 560 m: how much is the open world."
   def f64 dx=x+30.0,dz=z-10.0
   _step(330.0,560.0,sqrt(dx*dx+dz*dz))
}

;; The three nearby islands sit in a sheltered basin. Outside the
;; basin, warped coastlines open into river valleys and alpine ridges.
;; Keep in lockstep with isle.glsl for collision, props and footsteps.
fn _mainland(f64 x,f64 z) f64 {
   def f64 r=sqrt(x*x+z*z)
   if r<820.0 { return -9.0 }
   def f64 u=x+175.0*(_lattice(x*0.0016,z*0.0016,171)-0.5)
   def f64 v=z+175.0*(_lattice(x*0.0016,z*0.0016,172)-0.5)
   def f64 plate=(_lattice(u*0.00052,v*0.00052,173)-0.41)*5.5
   def f64 margin=(r-1080.0)/330.0
   def f64 coast=(plate<margin ? plate : margin)+0.33*(_lattice(u*0.003,v*0.003,174)-0.5)
   ;; The same winding zero contour cuts through coast and mountain.
   def f64 river=abs(_lattice(u*0.00091,v*0.00091,175)-0.5)*22.0-0.19
   coast<river ? coast : river
}

fn _highland(f64 x,f64 z,f64 edge) f64 {
   if edge>= -145.0 { return 0.0 }
   def f64 a=1.0-abs(2.0*_lattice(x*0.0018,z*0.0018,176)-1.0)
   def f64 b=1.0-abs(2.0*_lattice((x+z)*0.004,(z-x)*0.004,177)-1.0)
   def f64 mass=_step(145.0,485.0,-edge)
   mass*(18.0+235.0*a*a*(0.62+0.38*b*b)+21.0*b)
}

fn _far_inland(f64 x,f64 z) f64 {
   mut f64 best=_mainland(x,z)
   if x*x+z*z>1120.0*1120.0 { return best }
   for k in range(3) {
      def f64 nx=k==0 ? 445.0 : (k==1 ? -640.0 : -220.0),nz=k==0 ? 410.0 : (k==1 ? 250.0 : -560.0),r=k==0 ? 115.0 : (k==1 ? 150.0 : 95.0)
      def f64 rr=r*(0.78+0.44*_lattice(x*0.011+float(k)*9.1,z*0.011+4.3,95))
      def f64 dx=x-nx,dz=z-nz
      def f64 t=(rr-sqrt(dx*dx+dz*dz))/300.0
      if t>best { best=t }
   }
   best
}

fn _far_coast(f64 x,f64 z,f64 t) f64 { 50.0-300.0*t+30.0*(_lattice(x*0.017,z*0.017,78)-0.5) }

fn _far_woods(f64 x,f64 z) f64 { 0.12+0.88*_step(0.32,0.60,_lattice(x*0.0021,z*0.0021,79)) }

fn massif(f64 x,f64 z) f64 {
   "Only the home island has a massif. Its support is inside the near field."
   _massif_island(x,z)
}

fn coast(f64 x,f64 z,f64 o,f64 m) f64 {
   "Distance inland along an uneven coast: grass below 32, sand from 40, water near 58."
   def f64 f=far_mask(x,z)
   if f<=0.0 { return _coast_island(x,z,o,m) }
   def f64 e=_coast_island(x,z,o,_massif_island(x,z))
   e+(_far_coast(x,z,_far_inland(x,z))+_wobble(x,z)-e)*f
}

fn _shape(f64 x,f64 z,int octaves) f64 {
   def f64 o=outside(x,z),d=o>0.0 ? o : 0.0,mi=_massif_island(x,z)
   mut f64 e=_coast_island(x,z,o,mi)
   def f64 f=far_mask(x,z)
   if f>0.0 {
      def f64 t=_far_inland(x,z)
      e+=(_far_coast(x,z,t)+_wobble(x,z)-e)*f
   }
   ;; Beyond the outer shelf even the highest bar is below the bed
   ;; clamp. Inside the beach there is no need to evaluate shelf waves.
   if e>=242.0 { return -15.0 }
   def f64 swell=0.34*sin(x*0.071+1.3)*cos(z*0.063)+0.16*sin(x*0.19-z*0.13)
   def f64 rise=1.5+1.3*sin(x*0.061+0.4)*cos(z*0.053-1.1)
   mut f64 land= -0.93+swell*_step(3.0,26.0,d)+rise*_step(10.0,30.0,d)
   ;; Low dunes outside the play deck. An interrupted coastal ridge
   ;; leaves shallow cuts between the dunes and the water.
   if d>9.0 && e<48.0 {
      def f64 band=_step(9.0,23.0,d)*(1.0-_step(36.0,48.0,e))
      def f64 fold=sin(x*0.17+z*0.086+1.4*sin(z*0.13-x*0.05))
      ;; Broad grass hollows break the parallel dune lines. Keep their
      ;; derivatives small enough for a continuous walkable bank.
      def f64 basin=sin(z*0.099+x*0.042+0.95*sin(x*0.115-z*0.036))
      def f64 hollow=1.0-_step(0.0,0.64,abs(basin))
      land+=band*(0.36*fold+0.20*sin(z*0.32-x*0.095)+0.55-0.44*hollow)
   }
   if mi>0.0 { land+=mi*(5.0+66.0*mi*_ridge(x,z,octaves)) }
   if f>0.0 {
      land+=_highland(x,z,e)
      def f64 inland=f*(1.0-_step(-130.0,25.0,e))
      if inland>0.0 { land+=inland*(3.0+9.0*_lattice(x*0.004,z*0.004,76)+4.0*_lattice(x*0.013,z*0.013,77)) }
   }
   mut f64 h=land
   if e>30.0 {
      mut f64 slope= -1.2-0.07*(e-44.0)
      if e>52.0 {
         def f64 shelf=_step(52.0,85.0,e)
         def f64 relief=sin(x*0.085+z*0.041)*cos(z*0.071-x*0.025)
         def f64 bar=_step(56.0,65.0,e)*(1.0-_step(65.0,74.0,e))
         slope=slope-shelf*(6.4-1.6*relief)+bar*(0.58+0.4*relief)
      }
      def f64 bed=slope> -15.0 ? slope : -15.0
      h=land+(bed-land)*_step(30.0,47.0,e)
   }
   ;; Match isle.glsl: actual low dunes under the sand shading, fading out
   ;; at the grassy margin and the surf line so physics stays in sync.
   def f64 dune=_step(23.0,33.0,e)*(1.0-_step(47.0,55.0,e))
   if dune>0.0 { h+=dune*(0.72*(_lattice(x*0.095,z*0.095,44)-0.5)+0.22*(_lattice(x*0.24,z*0.24,45)-0.5)) }
   ;; Match isle.glsl: the ground under the climbing course (x -1..17,
   ;; z 55..122) never rises above the deck floor.
   if h<= -0.95 || x<= -6.0 || x>=22.0 || z<=50.0 || z>=127.0 { return h }
   def f64 qx=abs(x-8.0)-9.0,qz=abs(z-88.5)-33.5
   def f64 ox=qx>0.0 ? qx : 0.0,oz=qz>0.0 ? qz : 0.0
   mut f64 inner=qx>qz ? qx : qz
   if inner>0.0 { inner=0.0 }
   def f64 cd=sqrt(ox*ox+oz*oz)+inner
   def f64 low=h< -0.95 ? h : -0.95
   h+(low-h)*(1.0-_step(0.0,5.0,cd))
}

fn ground(f64 x,f64 z) f64 {
   "Surface height in world metres, including sculpted relief."
   _shape(x,z,6)+relief.sample(x,z)
}

fn surface(f64 x,f64 y,f64 z) str {
   "What a foot meets at a point: stone, grass, sand, rock or water."
   ;; On the meadow over the bunker the foot meets grass.
   def f64 o=y> -2.0 && bunker(x,z)<0.5 ? plots(x,z) : outside(x,z)
   if o<0.15 { return "stone" }
   def f64 h=ground(x,z)
   ;; Standing clear of the soil means a boulder or a built edge.
   if y>h+0.35 { return "rock" }
   if h<sea-0.05 { return "water" }
   def f64 m=massif(x,z)
   if (m>0.02 || h>18.0) && _steep(x,z,1.0)>0.85 { return "rock" }
   coast(x,z,o,m)>36.0 && h<2.4 ? "sand" : "grass"
}

fn _home(int i,int j) bool { i>=0 && j>=0 && i<_columns && j<26 }

fn _lane(f64 x,f64 z) bool { x> -2.0 && x<20.0 && z>55.0 && z<124.0 }

fn _steep(f64 x,f64 z,f64 e) f64 {
   def f64 h=_shape(x,z,3),a=_shape(x+e,z,3)-h,b=_shape(x,z+e,3)-h
   sqrt(a*a+b*b)/e
}

fn _tree_rock_clear(int i,int j,f64 x,f64 z,f64 tall,int species) bool {
   ;; Match isle.glsl treeFootprint: the widest stem flare or longest
   ;; exposed root, plus a small soil gap. Rock hulls fit the 1.35 ellipse.
   def f64 width=species==1 ? 0.016 : (species==2 ? 0.017 : (species==3 ? 0.019 : (species==4 ? 0.024 : 0.038)))
   def f64 foot=tall*width*(species==2 ? 1.7 : (species==1 ? 6.25 : 7.5))+0.16
   for rz in range(j-1,j+2) { for rx in range(i-1,i+2) {
         if _hash(rx,rz,34)>=0.29 { continue }
         def f64 px=_west+(float(rx)+0.1+0.8*_hash(rx,rz,31))*_cell,pz=_north+(float(rz)+0.1+0.8*_hash(rx,rz,32))*_cell
         def f64 dx=(x-px)/1.15,dz=z-pz,s=_hash(rx,rz,33)
         mut f64 limit=1.35*(0.37+1.7*s*s*s+0.53*s)+foot
         if dx*dx+dz*dz>=limit*limit { continue }
         def rock=boulder(rx,rz)
         if rock.len==0 { continue }
         limit=1.35*float(rock[2])+foot
         if dx*dx+dz*dz<limit*limit { return false }
      } }
   true
}

fn tree(int i,int j) list {
   "Trunk in a cell of the 8 m lattice as [x,z,height,species], or an empty list."
   def f64 x=_west+(float(i)+0.12+0.76*_hash(i,j,1))*_cell,z=_north+(float(j)+0.12+0.76*_hash(i,j,2))*_cell
   def f64 f=far_mask(x,z)
   if _home(i,j) ? _lane(x,z) : f<=0.0 { return [] }
   if f>0.0 && _hash(i,j,7)>=0.89*(1.0+(_far_woods(x,z)-1.0)*f) { return [] }
   def f64 o=outside(x,z)
   if o<=5.5 { return [] }
   def f64 m=massif(x,z),e=coast(x,z,o,m),s=_hash(i,j,4)
   ;; Match isle.glsl: conifers on hills, palms on sand, umbrella pines
   ;; among broadleaf and birch on the flats.
   def f64 kind=_hash(i,j,3)
   def int species=e>35.0 ? 2 : (m>0.05 && kind<0.70 ? 3 : (kind>0.74 ? 1 : (m<0.04 && kind>0.55 ? 4 : 0)))
   def f64 wood=_lattice(x*0.031+4.0,z*0.031+4.0,5)*0.75+_lattice(x*0.09,z*0.09,6)*0.25
   mut f64 want=species==2 ? (e<=47.0 ? 0.22 : 0.0) : _step(0.38,0.70,wood)*0.75+0.14
   if f>0.0 && species!=2 { want*=1.0+(_far_woods(x,z)-1.0)*f }
   if _hash(i,j,7)>=want || (m>0.0 && _steep(x,z,1.2)>=0.62) { return [] }
   if f>0.0 && _shape(x,z,3)-sea>150.0+30.0*s { return [] }
   def f64 tall=species==2 ? 6.2+3.0*s : (species==3 ? 6.0+4.2*s : (species==4 ? 6.8+3.4*s : 5.4+4.8*s))
   if !_tree_rock_clear(i,j,x,z,tall,species) { return [] }
   [x,z,tall,species]
}

fn boulder(int i,int j) list {
   "Boulder in a cell of the 8 m lattice as [x,z,size], or an empty list."
   def f64 x=_west+(float(i)+0.1+0.8*_hash(i,j,31))*_cell,z=_north+(float(j)+0.1+0.8*_hash(i,j,32))*_cell
   if !_home(i,j) && far_mask(x,z)<=0.0 { return [] }
   if _hash(i,j,34)>=0.29 { return [] }
   def f64 o=outside(x,z)
   if o<=7.0 || _lane(x,z) { return [] }
   def f64 m=massif(x,z),e=coast(x,z,o,m),s=_hash(i,j,33)
   if e>=60.0 { return [] }
   def f64 want=e>46.0 ? 0.26 : (m>0.05 ? 0.29 : 0.06)
   if _hash(i,j,34)>=want { return [] }
   [x,z,0.37+1.7*s*s*s+(m>0.05 ? 0.53*s : 0.0)]
}

fn _mesh_ground(f64 x,f64 z) f64 {
   ;; All tree sites lie inside meadow.glsl's fixed 1 m interior. Use its
   ;; actual triangle plane, including the shared diagonal, for the foot.
   def f64 a= -186.0+float(_floor(x+186.0)),b= -109.0+float(_floor(z+109.0))
   def f64 u=x-a,v=z-b
   if u+v<=1.0 {
      def f64 h=ground(a,b)
      return h+u*(ground(a+1.0,b)-h)+v*(ground(a,b+1.0)-h)
   }
   def f64 h=ground(a+1.0,b+1.0)
   h+(1.0-u)*(ground(a,b+1.0)-h)+(1.0-v)*(ground(a+1.0,b)-h)
}

fn tree_base(f64 x,f64 z) f64 {
   "Trunk foot on the fixed terrain triangles, shared by collisions and shadows."
   _mesh_ground(x,z)-0.12
}

fn _stem_span(int species) f64 { species==2 ? 0.92 : (species==3 ? 0.98 : (species==4 ? 0.84 : 0.72)) }

fn _stem_width(int species) f64 { species==1 ? 0.016 : (species==2 ? 0.017 : (species==3 ? 0.019 : (species==4 ? 0.024 : 0.038))) }

fn _stem_tip(f64 t,int species) f64 { species==2 ? 1.0 : 1.0-_step(species==3 ? 0.62 : 0.78,1.0,t) }

fn _stem_radius(f64 t,f64 tall,int species) f64 {
   ;; Match stemRadius in meadow.glsl before the angular buttress ridges.
   tall*_stem_width(species)*(1.0-(species==2 ? 0.45 : (species==3 ? 0.85 : 0.70))*t+
      (species==2 ? 0.7 : 1.1)*exp(-14.0*t))*_stem_tip(t,species)
}

fn _stem_curve(f64 t,f64 tall,f64 seed,int species,f64 lx,f64 lz) list {
   ;; Match the rendered nine-ring centreline in its static, wind-free pose.
   if species==2 { return [lx*t*(2.0-t)*0.8,lz*t*(2.0-t)*0.8] }
   def f64 up=_stem_span(species)*t
   if species==3 { return [lx*up,lz*up] }
   def f64 u=up/0.72<1.0 ? up/0.72 : 1.0,a=seed*18.85
   def f64 along=0.07*sin(u*3.6+seed*2.0+1.0)*tall*u*u,across=0.04*sin(u*2.4+0.6)*tall*u*u
   [lx*t*t+cos(a)*along-sin(a)*across,lz*t*t+sin(a)*along+cos(a)*across]
}

fn _trunk(int i,int j,list tree_) dict {
   def int species=int(tree_[3])
   def f64 x=float(tree_[0]),z=float(tree_[1]),tall=float(tree_[2])
   def f64 y=tree_base(x,z),span=_stem_span(species),seed=_hash(i,j,8)
   def f64 bend=species==2 ? 0.62 : (species==3 ? 0.05 : (species==4 ? 0.08 : 0.12))
   def f64 lx=(_hash(i,j,9)-0.5)*bend*tall,lz=(_hash(i,j,10)-0.5)*bend*tall
   mut list p=[],n=[],ix=[]
   for row in range(9) {
      def f64 t=float(row)/8.0,lo=row==0 ? 0.0 : float(row-1)/8.0,hi=row==8 ? 1.0 : float(row+1)/8.0
      def at=_stem_curve(t,tall,seed,species,lx,lz),a=_stem_curve(lo,tall,seed,species,lx,lz),b=_stem_curve(hi,tall,seed,species,lx,lz)
      def f64 dx=float(b[0])-float(a[0]),dy=tall*span*(hi-lo),dz=float(b[1])-float(a[1]),length=sqrt(dx*dx+dy*dy+dz*dz)
      def f64 ax=dx/length,ay=dy/length,az=dz/length,side=1.0/sqrt(ax*ax+ay*ay)
      def f64 ux=ay*side,uy= -ax*side,vx=uy*az,vy= -ux*az,vz=ux*ay-uy*ax
      if row==8 && species!=2 {
         ;; A single shared apex closes the tapered tree without collapsed
         ;; top quads or duplicated point vertices in the collision BVH.
         p=p.append(x+float(at[0])).append(y+tall*span).append(z+float(at[1]))
         n=n.append(ax).append(ay).append(az)
         continue
      }
      for k in range(8) {
         def f64 angle=float(k)*0.7853981633974483,c=cos(angle),s=sin(angle)
         def f64 nx=ux*c+vx*s,ny=uy*c+vy*s,nz=vz*s
         mut f64 radius=_stem_radius(t,tall,species)
         if species!=2 {
            ;; meadow.glsl's root flare: |cos|^3, decaying over about three rings.
            def f64 ridge=abs(cos(2.0*angle+seed*6.2832))
            radius*=1.0+(species==3 ? 0.40 : (species==1 ? 0.32 : 0.55))*exp(-5.0*t)*ridge*ridge*ridge
         }
         ;; 1.5 cm at the foot, at most 5.5 cm near a palm crown. This is a
         ;; contact allowance for quiet sway, not the full wind envelope.
         radius+=(0.015+0.040*t*t)*_stem_tip(t,species)
         p=p.append(x+float(at[0])+nx*radius).append(y+tall*span*t+ny*radius).append(z+float(at[1])+nz*radius)
         n=n.append(nx).append(ny).append(nz)
      }
   }
   for row in range(8) { for k in range(8) {
         def int a=row*8+k,b=row*8+(k+1)%8
         if row==7 && species!=2 { ix=ix.extend([a,64,b]) }
         else { ix=ix.extend([a,a+8,b,b,a+8,b+8]) }
      } }
   def int bottom=p.len/3
   p=p.append(x).append(y).append(z) n=n.append(0.0).append(-1.0).append(0.0)
   for k in range(8) { ix=ix.extend([bottom,k,(k+1)%8]) }
   if species==2 {
      def at=_stem_curve(1.0,tall,seed,species,lx,lz)
      def int top=p.len/3
      p=p.append(x+float(at[0])).append(y+tall*span).append(z+float(at[1]))
      n=n.append(0.0).append(1.0).append(0.0)
      for k in range(8) { ix=ix.extend([top,64+(k+1)%8,64+k]) }
   }
   {"positions":p,"normals":n,"indices":ix}
}

fn trunk(int i,int j) dict {
   "Closed static trunk surface in a tree cell, or empty arrays when absent."
   def t=tree(i,j)
   t.len==4 ? _trunk(i,j,t) : {"positions":[],"normals":[],"indices":[]}
}

fn _hull(int i,int j,f64 x,f64 y,f64 z) f64 {
   ;; Radius of the boulder toward a unit direction. Same planes as rock().
   mut f64 r=1.35
   for k in range(11) {
      def f64 a=_hash(i,j,40+k)*2.0-1.0,b=_hash(i,j,60+k)*2.0-1.0,c=_hash(i,j,80+k)*2.0-1.0
      def f64 d=(x*a+y*b+z*c)/sqrt(a*a+b*b+c*c)
      if d>0.05 {
         def f64 w=(0.72+0.22*_hash(i,j,100+k))/d
         if w<r { r=w }
      }
   }
   r
}

fn _boulder(int i,int j,list b) dict {
   ;; The boulder's hull as six 3x3 patches toward rock()'s planes.
   def f64 x=float(b[0]),z=float(b[1]),size=float(b[2]),y=ground(x,z)-size*0.21
   mut list p=[],n=[],ix=[]
   for face in range(6) {
      def int s=p.len/3
      for k in range(9) {
         def f64 u=float(k%3)-1.0,v=float(k/3)-1.0,side=face%2==0 ? 1.0 : -1.0
         def f64 a=face<2 ? side : (face<4 ? v : u),c=face<2 ? u : (face<4 ? side : v),e=face<2 ? v : (face<4 ? u : side)
         def f64 inv=1.0/sqrt(a*a+c*c+e*e)
         def f64 r=_hull(i,j,a*inv,c*inv,e*inv)*size
         p=p.append(x+a*inv*r*1.15).append(y+c*inv*r*0.80).append(z+e*inv*r)
         n=n.append(a*inv).append(c*inv).append(e*inv)
      }
      for q in [0,1,3,4] {
         if face%2==0 { ix=ix.extend([s+q,s+q+1,s+q+4,s+q,s+q+4,s+q+3]) }
         else { ix=ix.extend([s+q,s+q+4,s+q+1,s+q,s+q+3,s+q+4]) }
      }
   }
   {"positions":p,"normals":n,"indices":ix}
}

fn props(f64 x0,f64 z0,f64 x1,f64 z1) dict {
   "Trunks and boulders of the continents' lattice cells in a box, as one surface."
   ;; The island's own 34x26 cells are in mesh(); only cells beyond them here.
   def int i0=_floor((x0-_west)/_cell),i1=_floor((x1-_west)/_cell),j0=_floor((z0-_north)/_cell),j1=_floor((z1-_north)/_cell)
   props_rows(i0,i1,j0,j1+1)
}

fn lattice_row(f64 z) int {
   "Row of the 8 m tree and boulder lattice holding z."
   _floor((z-_north)/_cell)
}

fn lattice_column(f64 x) int {
   "Column of the 8 m tree and boulder lattice holding x."
   _floor((x-_west)/_cell)
}

fn props_rows(int i0,int i1,int j0,int j1) dict {
   "Trunks and boulders of the lattice cells i0..i1, rows j0 up to j1, as one surface."
   mut list p=[],n=[],ix=[]
   for j in range(j0,j1) { for i in range(i0,i1+1) {
         if _home(i,j) { continue }
         def t=tree(i,j)
         if t.len==4 {
            def int s=p.len/3
            def stem=_trunk(i,j,t)
            p=p.extend(stem["positions"]) n=n.extend(stem["normals"])
            for index in stem["indices"] { ix=ix.append(s+int(index)) }
         }
         def b=boulder(i,j)
         if b.len==3 {
            def int s=p.len/3
            def rock=_boulder(i,j,b)
            p=p.extend(rock["positions"]) n=n.extend(rock["normals"])
            for index in rock["indices"] { ix=ix.append(s+int(index)) }
         }
      } }
   {"positions":p,"normals":n,"indices":ix}
}

fn mesh() dict {
   "Collision surface of the island, with trunks and boulders."
   ;; Cover the rendered dense island and southern swimming shelf. Share
   ;; meadow.glsl's z=-109 grid origin while retaining the north edge at
   ;; z=165, in two-metre cells with the (x+2,z) to (x,z+2) diagonal. The
   ;; rendered terrain uses one-metre cells; a one-metre collision mesh took
   ;; 7 s to build, against centimetres of difference underfoot.
   def int wide=186,deep=137
   def f64 pace=2.0,south= -109.0
   def int count=(wide+1)*(deep+1)
   mut list p=list(count*3),n=list(count*3),ix=list(wide*deep*6),h=list(count)
   for j in range(deep+1) { for i in range(wide+1) { h=h.append(ground(-186.0+float(i)*pace,south+float(j)*pace)) } }
   def int row=wide+1
   for j in range(deep+1) { for i in range(wide+1) {
         def int a=j*row+(i>0 ? i-1 : i),b=j*row+(i<wide ? i+1 : i),c=(j>0 ? j-1 : j)*row+i,d=(j<deep ? j+1 : j)*row+i
         def f64 u=(float(h[a])-float(h[b]))/(2.0*pace),v=(float(h[c])-float(h[d]))/(2.0*pace),inv=1.0/sqrt(1.0+u*u+v*v)
         p=p.append(-186.0+float(i)*pace).append(float(h[j*row+i])).append(south+float(j)*pace)
         n=n.append(u*inv).append(inv).append(v*inv)
         if i<wide && j<deep {
            def int s=j*row+i
            ;; Divers can reach the entire bed.
            ix=ix.append(s).append(s+row).append(s+1).append(s+1).append(s+row).append(s+row+1)
         }
      } }
   for j in range(26) { for i in range(_columns) {
         def t=tree(i,j)
         if t.len==4 {
            def int s=p.len/3
            def stem=_trunk(i,j,t)
            p=p.extend(stem["positions"]) n=n.extend(stem["normals"])
            for index in stem["indices"] { ix=ix.append(s+int(index)) }
         }
         def b=boulder(i,j)
         if b.len==3 {
            def int s=p.len/3
            def rock=_boulder(i,j,b)
            p=p.extend(rock["positions"]) n=n.extend(rock["normals"])
            for index in rock["indices"] { ix=ix.append(s+int(index)) }
         }
      } }
   {"positions":p,"normals":n,"indices":ix}
}

fn shore(f64 x,f64 z) list {
   "Local coast value and unit direction toward open water."
   mut f64 best=-1e9,bx=0.0,bz=1.0
   for k in range(8) {
      def f64 a=float(k)*0.785398,sx=x+25.0*cos(a),sz=z+25.0*sin(a)
      def f64 mm=massif(sx,sz)
      def f64 ee=coast(sx,sz,outside(sx,sz),mm)
      if ee>best { best=ee bx=cos(a) bz=sin(a) }
   }
   [coast(x,z,outside(x,z),massif(x,z)),bx,bz]
}
