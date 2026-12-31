;; Endless block world. Every chunk is a pure function of the seed and its
;; coordinates: ground, rivers, caves, trees and floating islands are sampled
;; at cell centres in metres, so any thread may build any chunk in any order.
;; Nine nested square windows follow the player; each level doubles the cell
;; size (0.5 m to 128 m) and wraps its chunks into fixed slots, so moving only
;; rebuilds the strip that came into view. A coarse chunk is drawn until all
;; four finer ones over it are ready, which leaves no holes while streaming.
;; Broken and placed blocks are a short list of edits laid over the function;
;; a chunk redraws from it on a worker while its old mesh stays on screen.
module core.os.render.viewer.graphics.voxel.terrain(surface,STYLES,SHAPES,land_setting,land_configure,land_hurry,land_reshaped,block_undo,block_redo,block_mirror,block_built,block_file,block_save,block_load,block_export,eye,strike,brush,selection,voxel,fire_step,freeze,frozen,cache_stats,step,settle,lost,draw,draw_water,release,stats,height,sea_level,live,aim,edit,forget,materials,outline,cascade,under_sky,snowing,reach,shelter,veil,SEA,PLAZA,LEVELS)
use core
use core.os.render.viewer.graphics.voxel.stamps as stamps
use core.math (sin,cos,abs,floor,sqrt,atan2,exp)
use core.os (thread_spawn,thread_join,ticks,msleep)
use core.os.render.viewer.graphics.environment.weather as weather
use core.os.render.viewer.graphics.environment.spectrum as spectrum
use core.os.render.viewer.graphics.environment.daylight as daylight
use core.os.render.viewer.graphics.voxel.bricks as bricks
use core.os.render.viewer.graphics.voxel.trees as flora
use core.math.simd as simd
use core.os.atomic as atom
use core.os.info as info
use core.common as common
use core.os.render as gfx
use core.os.render.viewer.graphics.geometry.matrix as m
use core.os.render.viewer.base.shared (store_vertex64_typed)
use core.math.physics.bvh as tri
use core.math.physics.trace as trace
use core.os.fs as osfs
use core.os (file_read)
use core.math.parse.data.json (json_encode,json_decode)
use core.os.render.viewer.base.shared.sessionfile as sessionfile
use core.math.parse.3d.gltf.builder as builder
use core.os.render.viewer.engine.world.parts.solid as solid

def f64 SEA= -8.0 ; metres; cells count up from here at every level
def f64 PLAZA=4.0 ; half size of the level ground at the origin
def int LEVELS=9
def int CH=32 ; cells along a chunk
def int NX=34 ; with one cell of neighbour on each side
def int LAYER=1156 ; NX*NX
def int TALL=512 ; cells a chunk may span upwards
def int QUADS=30000
def f64 FINE=0.5

;; Materials. 20 is water and 21 its surface from below.
def int ROCK=1
def int SLATE=2
def int DIRT=3
def int GRASS=4
def int DRY=5
def int LUSH=6
def int SAND=7
def int RED=8
def int BAND=9
def int SNOW=13
def int BARK=14
def int PINE=15
def int OAK=17
def int AMBER=18
def int MAPLE=19
def int WATER=20
def int GLOW=22
def int LAVA=23
def int BASALT=24
def int HEM=0x40000000 ; face key: buried along a chunk edge
def int FALLS=25 ; water in the air
def int PALE=26
def int LAND=27 ; the sloped ground of the far levels
def int SMOOTH=5 ; first level drawn as slopes instead of blocks

;; One land, two skins: 5 builds the near levels from blocks, 0 lays the
;; sloped ground over every level.
mut int _sloped_from=0
def int SOFT=120 ; info bits of the smooth skin (detail 15)
def int RIM=35 ; corners along a sloped chunk, one spare on each side
def int RIMS=1225 ; RIM*RIM
def f64 FADE=0.58 ; seconds one level of detail takes to turn into another
mut int _side=10 ; chunks along a window; even, so levels nest
def int JOB=208 ; heights at 160, the trees of a near chunk at 192, their number at 200
mut bool _freeze=false
mut bool _preload=false,_preload_dirty=false
mut int _cache_mb=0
mut ptr _scratch=0
mut int _last_key= -1
mut int _layers=0
mut int _crew_n=4 ; chunks built at once
mut ptr _shown=0 ; [weight, finer, wanted, spare] a slot: what the eye sees now
mut list _ghosts=[] ; [mesh, water, level, cx, cz, weight] of chunks that left while in view
mut int _faded=0 ; clock of the last blend
mut ptr _nodes=0 ; [cx,cz,state,tree,quads] a slot; state 2 is ready
mut list _meshes=[]
mut list _waters=[]
mut bool _wet=false
mut ptr _origin=0 ; first chunk of each level's window, x and z
mut ptr _slabs=0 ; draw records a slot: ground, water
mut ptr _run=0 ; what the next `block_run` draws
mut ptr _planes=0 ; the view, in this world's space
mut ptr _bounds=0 ; min and max vertex height per slot
mut ptr _visible=0 ; compact draw lists by level
mut ptr _crew=0
mut list _threads=[]
mut ptr _palette=0
mut ptr _queue=0
mut int _pending=0
mut int _ready=0
mut int _quads=0
mut ptr _root=0
mut ptr _links=0 ; the trees hung on the player's collision chain
mut int _linked=0
mut int _link_x=1000000000
mut int _link_z=0
mut bool _relink=true
mut list _retired=[] ; [mesh, frame] still in use by frames in flight
mut int _frame=0
def int MARK=1048576 ; owner of terrain faces in the collision trees
def f64 HALL=64.0 ; how deep the great halls reach under the surface
def int EDIT_LEVELS=4 ; levels that show placed blocks
def int DIG_CELLS=54 ; half-metres that can be dug; chunks reach a little lower
mut ptr _edits=0 ; [x,y,z,kind,sky] cells of FINE, y up from SEA
mut int _edit_count=0
mut int _edit_room=0
mut dict _edit_at={} ; packed cell to index
mut dict _by_chunk={} ; edit indices including the neighbour margin at each level
mut int _serial=0 ; raised by every edit
mut list _stamp=[] ; edit serial each slot was built from
mut ptr _stale=0 ; one byte a slot: built, but to be built again
mut int _stale_n=0
mut int _stale_from=0 ; no stale slot stands before this one

fn _mark_stale(int slot) {
   if load8(_stale,slot)!=0 { return }
   store8(_stale,1,slot) _stale_n+=1
   if slot<_stale_from { _stale_from=slot }
}

fn _next_stale() int {
   ;; The chunks at hand come before their distant copies.
   def int count=LEVELS*_side*_side
   while _stale_from<count {
      def int slot=_stale_from
      _stale_from+=1
      if load8(_stale,slot)!=0 { store8(_stale,0,slot) _stale_n-=1 return slot }
   }
   _stale_n=0
   -1
}

mut ptr _probe=0
mut dict _aimed={}
mut list _kinds=[]

;; ---- Noise ----------------------------------------------------------------
mut int _seed=0

fn _mix(int x,int z,int salt) int {
   mut int h=((x&0xffffffff)*0x27d4eb2d+(z&0xffffffff)*0x165667b1+(salt+_seed*7919)*0x9e3779b9)&0xffffffff
   h=h^(h>>15)
   h=(h*0x5ebca6b)&0xffffffff
   h=h^(h>>13)
   h=(h*0x42b2ae35)&0xffffffff
   h^(h>>16)
}

fn _unit(int x,int z,int salt) f64 { float(_mix(x,z,salt)>>8)/16777216.0 }

fn _ifloor(f64 x) int {
   def int i=int(x)
   float(i)>x ? i-1 : i
}

fn _ease(f64 a,f64 b,f64 x) f64 {
   def f64 t=x<=a ? 0.0 : (x>=b ? 1.0 : (x-a)/(b-a))
   t*t*(3.0-2.0*t)
}

fn _corner(int i,int j,int salt,f64 dx,f64 dz) f64 {
   def int h=_mix(i,j,salt)
   (float(h&1023)*0.001955-1.0)*dx+(float((h>>10)&1023)*0.001955-1.0)*dz
}

fn _noise(f64 x,f64 z,int salt) f64 {
   ;; Gradient noise, about -1 to 1.
   def int i=_ifloor(x),j=_ifloor(z)
   def f64 f=x-float(i),g=z-float(j)
   def f64 u=f*f*f*(f*(f*6.0-15.0)+10.0),v=g*g*g*(g*(g*6.0-15.0)+10.0)
   def f64 a=_corner(i,j,salt,f,g),b=_corner(i+1,j,salt,f-1.0,g)
   def f64 c=_corner(i,j+1,salt,f,g-1.0),d=_corner(i+1,j+1,salt,f-1.0,g-1.0)
   def f64 p=a+(b-a)*u,q=c+(d-c)*u
   2.2*(p+(q-p)*v)
}

fn _fbm(f64 x,f64 z,int salt,int octaves) f64 {
   mut f64 sum=0.0,gain=0.5,s=1.0
   mut int k=0
   while k<octaves { sum+=gain*_noise(x*s,z*s,salt+k) gain*=0.5 s*=2.03 k+=1 }
   sum
}

fn _ridged(f64 x,f64 z,int salt,int octaves) f64 {
   ;; Each octave is weighted by the one before: detail gathers on ridges.
   mut f64 sum=0.0,gain=0.55,weight=1.0,s=1.0
   mut int k=0
   while k<octaves {
      ;; A differentiable crest keeps coincident noise zeroes from
      ;; pinching the skyline into needles.
      def f64 r=abs(_noise(x*s,z*s,salt+k))
      def f64 e=1.0-(r<0.11 ? 0.055+r*r/0.22 : r)
      def f64 v=e*e*weight
      sum+=gain*v
      weight=v>1.0 ? 1.0 : v
      gain*=0.5 s*=2.07 k+=1
   }
   sum
}

fn _value3(f64 x,f64 y,f64 z,int salt) f64 {
   def int i=_ifloor(x),j=_ifloor(y),k=_ifloor(z)
   def f64 f=x-float(i),g=y-float(j),h=z-float(k)
   def f64 u=f*f*(3.0-2.0*f),v=g*g*(3.0-2.0*g),w=h*h*(3.0-2.0*h)
   def int s=salt+j*131,t=s+131
   def f64 a=_unit(i,k,s),b=_unit(i+1,k,s),c=_unit(i,k+1,s),d=_unit(i+1,k+1,s)
   def f64 e=_unit(i,k,t),n=_unit(i+1,k,t),o=_unit(i,k+1,t),p=_unit(i+1,k+1,t)
   def f64 lo=a+(b-a)*u+(c-a)*w+(a-b-c+d)*u*w
   def f64 hi=e+(n-e)*u+(o-e)*w+(e-n-o+p)*u*w
   2.0*(lo+(hi-lo)*v)-1.0
}

;; ---- World settings -------------------------------------------------------
;; One generator for every world: a style is how the land is skinned, a shape
;; which of its parts take part, and the rest scale them.
def list STYLES=["Voxel","Natural"]
def list SHAPES=["Mixed","Highlands","Canyons","Archipelago","Stone towers","Meadows","Flat","Craters"]
mut int _style=1
mut int _shape_id=0
mut f64 _relief=1.0
mut f64 _woods=1.0
mut bool _islands=true
mut bool _hollow=true
mut dict _wanted={}
mut int _wanted_at=0
mut int _lifted=0
mut dict _shelves={} ; edits of the other worlds of this session

fn land_setting(str key) f64 {
   "A setting of the world: style, shape, seed, relief, woods, islands or caves. What was asked for last, even before it is applied."
   if _wanted.contains(key) { return float(_wanted[key]) }
   if key=="style" { return float(_style) }
   if key=="shape" { return float(_shape_id) }
   if key=="seed" { return float(_seed) }
   if key=="relief" { return _relief }
   if key=="woods" { return _woods }
   if key=="islands" { return _islands ? 1.0 : 0.0 }
   if key=="caves" { return _hollow ? 1.0 : 0.0 }
   0.0
}

fn land_configure(str key,f64 value) bool {
   "Ask for a setting. The land changes a moment after the last request, so a menu can run through its values."
   ;; Low poly and realistic were two styles once; saved worlds may say 2.
   def f64 v=key=="style" && value>1.0 ? 1.0 : value
   if land_setting(key)==v { return false }
   _wanted[key]=v _wanted_at=ticks()
   if !_nodes { _=_apply_world() }
   true
}

fn land_hurry() { "Settings are settled: change the land at the next step, not a moment later." _wanted_at=0 }

fn _world_key() str { to_str(_shape_id)+"/"+to_str(_seed)+"/"+to_str(_relief) }

fn _apply_world() bool {
   if _wanted.len==0 { return false }
   ;; No worker may see a change half way through a chunk.
   if _nodes { for w in range(_crew_n) { if _threads[w] { _finish(w) } } }
   def str was=_world_key()
   def dict now={}
   for key in ["style","shape","seed","relief","woods","islands","caves"] { now[key]=land_setting(key) }
   _wanted={}
   def bool only_style=int(now["shape"])==_shape_id && int(now["seed"])==_seed && float(now["relief"])==_relief &&
   float(now["woods"])==_woods && (float(now["islands"])>0.5)==_islands && (float(now["caves"])>0.5)==_hollow
   _style=int(now["style"]) _shape_id=int(now["shape"]) _seed=int(now["seed"])
   _relief=float(now["relief"]) _woods=float(now["woods"])
   _islands=float(now["islands"])>0.5 _hollow=float(now["caves"])>0.5
   _sloped_from=_style==0 ? SMOOTH : 0
   if !only_style { _lifted=_frame+90 }
   if _world_key()!=was {
      ;; What was built stays with its own world.
      _shelves[was]=[_edits,_edit_count,_edit_room,_edit_at,_by_chunk]
      def next=_shelves.get(_world_key(),[0,0,0,{},{}])
      _edits=next[0] _edit_count=int(next[1]) _edit_room=int(next[2]) _edit_at=next[3] _by_chunk=next[4]
      _fires=[] _preview_key=[] _strokes=[] _undone=[]
   }
   bricks.clear() _last_key= -1 _serial+=1
   if _nodes {
      for slot in range(LEVELS*_side*_side) {
         if load64(_nodes,40*slot+16)==2 { _stamp[slot]= -1 _mark_stale(slot) }
      }
   }
   true
}

fn land_reshaped() bool {
   "True for a moment after the land changed: whoever stands in it belongs on top."
   _frame<_lifted
}

fn _climate(f64 x,f64 z,f64 v) f64 {
   ;; Canyon country is dry everywhere, other shapes keep the climate.
   _shape_id==2 ? v*0.35+0.42 : (_shape_id==5 ? v*0.3-0.05 : v)
}

;; ---- Land -----------------------------------------------------------------
;; The map is read away from its origin, which puts the spawn in a green bowl
;; between high ranges.
fn _far(f64 x,f64 z) f64 {
   ;; 0 around the spawn, 1 out where countries and seas are kilometres wide.
   def f64 d=x*x+z*z
   d<2250000.0 ? 0.0 : _ease(1500.0,5500.0,sqrt(d))
}

fn _chain(f64 x,f64 z) f64 {
   ;; Where the great ranges stand. The outline is bent and turned, so
   ;; foothills run out in spurs and no range ends in a straight wall.
   def f64 a=x+1300.0*_noise(x/3300.0,z/3300.0,114)+380.0*_noise(x/980.0,z/980.0,115)
   def f64 b=z+1300.0*_noise(x/3300.0,z/3300.0,116)+380.0*_noise(x/980.0,z/980.0,117)
   _noise((0.79*a-0.61*b)/6800.0+4.2,(0.79*b+0.61*a)/6800.0-1.7,61)
}

fn _shore(f64 x,f64 z) f64 {
   ;; The coast of the far seas: below 0 on land, rising out to the deep. Bent
   ;; twice at the scale of countries, so it winds into bays, hooks and sounds.
   def f64 bx=1500.0*_noise(x/6100.0+8.1,z/6100.0,107)+260.0*_noise(x/1250.0,z/1250.0,108)
   def f64 bz=1500.0*_noise(x/6100.0,z/6100.0-4.7,109)+260.0*_noise(x/1250.0,z/1250.0,110)
   ;; Turned off the axes of the noise, or long coasts run due north.
   def f64 u=0.83*(x+bx)+0.56*(z+bz),v=0.83*(z+bz)-0.56*(x+bx)
   _noise(u/9800.0+2.6,v/9800.0-0.8,103)+0.34*_noise(u/3100.0,v/3100.0,104)+0.10*_noise(u/700.0,v/700.0,105)
}

fn _crater(f64 x,f64 z) f64 {
   ;; What fell from the sky: a bowl with a flat floor, a raised rim and, in
   ;; the big ones, a peak in the middle. Rare on Earth, all over on a moon.
   def bool moon=_shape_id==7
   if !moon && x*x+z*z<6250000.0 { return 0.0 }
   mut f64 sum=0.0
   for pass in range(moon ? 3 : 1) {
      def f64 side=moon ? (pass==0 ? 1700.0 : (pass==1 ? 610.0 : 190.0)) : 6400.0
      def int i=_ifloor(x/side),j=_ifloor(z/side)
      for b in range(j-1,j+2) {
         for a in range(i-1,i+2) {
            def int s=_mix(a,b,120+pass)
            if !moon && (s&3)!=0 { continue }
            def f64 pick=float((s>>4)&255)/255.0,r=side*(moon ? 0.16+0.30*pick*pick : 0.035+0.045*pick)
            def f64 dx=x-(float(a)+0.15+0.7*float((s>>12)&255)/255.0)*side,dz=z-(float(b)+0.15+0.7*float((s>>20)&255)/255.0)*side
            def f64 d2=dx*dx+dz*dz
            if d2>=4.0*r*r { continue }
            def f64 t=sqrt(d2)/r,deep=low_of(r*0.23,72.0)
            ;; The bowl flattens towards its floor, the rim falls off outside.
            def f64 bowl=t<1.0 ? -1.0+1.28*_ease(0.42,1.0,t) : 0.28*(2.0-t)*(2.0-t)*(2.0-t)
            def f64 peak=r>120.0 ? 0.42*(1.0-_ease(0.0,0.24,t)) : 0.0
            sum+=deep*(bowl+peak)*(moon ? 0.8 : 1.0)
         }
      }
   }
   sum
}

fn low_of(f64 a,f64 b) f64 { a<b ? a : b }

fn _dryness(f64 x,f64 z) f64 {
   def f64 near=_noise(x/1300.0,z/1300.0,41)+0.12*_noise(x/170.0,z/170.0,42),far=_far(x,z)
   if far<=0.0 { return _climate(x,z,near) }
   ;; Rain comes from the sea: green coasts, dry hearts of the continents.
   def f64 damp=_shape_id>=5 || _shape_id==3 ? 0.0 : 0.16-0.30*_ease(-0.62,-0.02,_noise((0.83*x+0.56*z)/9800.0+2.6,(0.83*z-0.56*x)/9800.0-0.8,103))
   _climate(x,z,near*(1.0-0.62*far)+far*(0.92*_noise(x/8200.0+1.7,z/8200.0+5.1,101)-0.04+damp))
}

fn _ocean(f64 x,f64 z) f64 {
   ;; How far out at sea, 0 on land to 1 over the deep.
   if _shape_id==3 {
      ;; Islands all round, from the first beach on.
      def f64 d=x*x+z*z
      return d<14400.0 ? 0.0 : _ease(120.0,420.0,sqrt(d))*_ease(-0.16,0.10,_noise(x/1500.0+2.6,z/1500.0-0.8,103)+0.34*_noise(x/520.0,z/520.0,104))
   }
   if _shape_id>=5 { return 0.0 }
   def f64 far=_far(x,z)
   if far<=0.0 { return 0.0 }
   far*_ease(-0.02,0.20,_shore(x,z))
}

fn _cold(f64 x,f64 z,f64 h) f64 {
   def f64 far=_far(x,z),wide=far<=0.0 ? 0.0 : far*(1.05*_noise(x/9000.0-3.3,z/9000.0+2.9,102)-0.03)
   0.8*(1.0-0.62*far)*_noise(x/1700.0+7.3,z/1700.0,43)+wide+0.10*_noise(x/60.0,z/60.0,44)+(h<50.0 ? h-20.0 : 30.0+0.62*(h-50.0))/170.0
}

fn _wild(f64 x,f64 z) f64 {
   if !_hollow { return 0.0 }
   ;; Where halls and arches run through the rock, 0 to 1.
   if x*x+z*z<6400.0 { return 0.0 }
   _ease(-0.12,0.16,_noise(x/540.0,z/540.0,93))
}

fn _karst(f64 x,f64 z) f64 { _shape_id>=5 || _shape_id==2 ? 0.0 : _ease(_shape_id==4 ? -0.55 : 0.06,_shape_id==4 ? -0.35 : 0.20,_noise(x/1150.0+3.1,z/1150.0,91)) }

fn _towers(f64 x,f64 z) f64 {
   ;; Stone pillars: the tallest of the jittered neighbours over a point.
   def f64 wx=x+9.0*_noise(x/31.0,z/31.0,94)+2.5*_noise(x/9.0,z/9.0,93),wz=z+9.0*_noise(x/31.0,z/31.0,95)+2.5*_noise(x/9.0,z/9.0,90)
   def f64 u=wx/86.0,v=wz/86.0
   def int i=_ifloor(u),j=_ifloor(v)
   def f64 crowd=0.55+0.45*_noise(x/260.0,z/260.0,96)
   mut f64 best=0.0
   mut int b=j-1
   while b<=j+1 {
      mut int a=i-1
      while a<=i+1 {
         def int s=_mix(a,b,97)
         a+=1
         if float((s>>20)&1023)/1023.0>crowd+0.14 { continue }
         ;; Long in one direction, as if a wall had been worn into stumps.
         def f64 ox=(u-float(a-1)-0.2-0.6*float(s&255)/255.0)*86.0,oz=(v-float(b)-0.2-0.6*float((s>>8)&255)/255.0)*86.0
         def f64 lean=0.25*float((s>>12)&3)-0.375,dx=ox+lean*oz,dz=oz-lean*ox
         def f64 r=17.0+23.0*float((s>>16)&15)/15.0,d=sqrt(dx*dx+dz*dz)
         if d>=r*1.75 { continue }
         ;; A domed crown, a sheer face with one ledge, then a long skirt of
         ;; fallen stone that the woods can climb.
         def f64 tall=(34.0+88.0*float((s>>4)&255)/255.0)*crowd
         def f64 k=d/r,h=tall*(1.0-0.20*k*k)*(1.0-0.34*_ease(0.60,0.72,k)-0.40*_ease(0.86,1.02,k))*(1.0-_ease(0.94,1.75,k))
         if h>best { best=h }
      }
      b+=1
   }
   best
}

fn _volcano(f64 x,f64 z,int what) f64 {
   ;; `what` 0: height of the cone, 1: how much a point is molten.
   if _shape_id>=5 { return 0.0 }
   def f64 u=x/2300.0,v=z/2300.0
   def int i=_ifloor(u),j=_ifloor(v)
   def int s=_mix(i,j,98)
   if (s&3)==0 { return 0.0 }
   ;; Away from home only one country in eight has its fire mountain.
   if x*x+z*z>16000000.0 && ((s>>24)&7)>0 { return 0.0 }
   def f64 cx=(float(i)+0.32+0.36*float((s>>4)&255)/255.0)*2300.0,cz=(float(j)+0.32+0.36*float((s>>12)&255)/255.0)*2300.0
   if cx*cx+cz*cz<810000.0 { return 0.0 }
   def f64 dx=x-cx,dz=z-cz,d=sqrt(dx*dx+dz*dz)
   if d>=640.0 { return 0.0 }
   def f64 rim=58.0+26.0*float((s>>20)&15)/15.0
   def f64 far=d+0.01,ux=dx/far,uz=dz/far
   if what==1 {
      if d<rim*0.80 { return 1.0 }
      ;; Streams leave the crater and run straight down the cone.
      def f64 n=abs(_noise(ux*2.6+0.22*_noise(x/70.0,z/70.0,99),uz*2.6+d/900.0,(s&255)+300))
      return d<430.0 && n<0.045*(1.0-d/520.0) ? 1.0 : 0.0
   }
   def f64 k=1.0-d/640.0,lip=1.0-rim/640.0
   def f64 crag=1.0+0.10*_noise(ux*5.0,uz*5.0,(s&255)+310)
   if d<rim { return 330.0*lip*lip*crag-64.0*(1.0-_ease(0.78,1.0,d/rim)) }
   330.0*k*k*crag
}

fn high_ground(f64 h) f64 { h>0.0 ? 0.8*h : 0.0 }

fn height(f64 x,f64 z) f64 { _sample(x,z,FINE) }

fn _sample(f64 x,f64 z,f64 spacing) f64 {
   "Ground height in metres. Continuous; chunks round it to their own cells."
   ;; Keep the starting clearing walkable.
   def f64 ax=abs(x)-2.0,az=abs(z-6.0)-8.0,wide=ax>az ? ax : az,edge=wide<0.0 ? 0.0 : wide
   if edge<=PLAZA { return 0.0 }
   if _shape_id==6 { return 0.0 }
   def f64 wx=x+70.0*_noise(x/520.0,z/520.0,1),wz=z+70.0*_noise(x/520.0,z/520.0,2)
   def f64 land=_fbm(wx/1900.0,wz/1900.0,3,3)
   def f64 range=_shape_id==5 ? 0.0 : _ease(_shape_id==1 ? -0.75 : -0.10,_shape_id==1 ? -0.05 : 0.42,_noise(x/2100.0+0.4,z/2300.0+0.3,11)+0.5*land)
   def f64 low=9.0+52.0*land
   mut f64 h=low+40.0*_fbm(wx/230.0,wz/230.0,17,5)*(0.45+0.55*_ease(-0.5,0.4,land)+range)
   ;; Great faults lift whole countries: walls that run for kilometres.
   def f64 fault=_noise(wx/1350.0,wz/1350.0,39)+0.05*_noise(wx/75.0,wz/75.0,40)
   h+=74.0*_ease(-0.022,0.022,fault)*(1.0-0.6*range)+46.0*_ease(0.27,0.30,fault)
   if _shape_id==5 { h=low*0.5+13.0*_fbm(wx/330.0,wz/330.0,17,4)+6.0 }
   elif h>18.0 {
      ;; Water has worn every hillside: hollows that join on the way down and
      ;; spurs between them, finer towards the top.
      def f64 worn=_ease(18.0,90.0,h),a=1.0-abs(_noise(wx/142.0,wz/142.0,111)),b=1.0-abs(_noise(wx/51.0+0.6*a,wz/51.0-0.6*a,112))
      h-=worn*(15.0*a*a*a*a+5.5*b*b*b)
   }
   if range>0.0 {
      def f64 r=_ridged(wx/780.0,wz/780.0,23,5)
      h+=range*r*r*430.0
      ;; Rain: gullies gather downhill, deeper the higher the wall above them.
      def f64 g=1.0-abs(_noise(wx/88.0+0.8*r,wz/88.0-0.8*r,33)),f=1.0-abs(_noise(wx/37.0,wz/37.0-r,34))
      h-=range*r*(34.0*g*g*g+11.0*f*f)
      ;; Some faces break into cliffs, bench over bench.
      def f64 cliffs=range*_ease(-0.34,0.22,_noise(x/410.0,z/410.0,35))
      if cliffs>0.0 {
         def f64 k=h/41.0+0.55*_noise(x/150.0,z/150.0,36)+0.12*_noise(x/29.0,z/29.0,41),q=floor(k)
         ;; Each bench leans a little, so soil, snow and trees hold on it.
         h+=cliffs*(q+0.30*(k-q)+0.70*_ease(0.56,0.84,k-q)-k)*41.0
      }
   }
   ;; Far from the spawn stand whole chains that reach through the clouds.
   mut f64 massif=0.0
   if edge>1100.0 {
      massif=_ease(1100.0,3600.0,edge)*_ease(0.02,0.56,_chain(x,z))
      if massif>0.0 {
         def f64 r=_ridged(wx/2300.0,wz/2300.0,65,6)
         h+=massif*(90.0+900.0*r*r)
      }
   }
   def f64 mesa=_ease(0.24,0.40,_dryness(x,z))*(1.0-range)*(1.0-massif)
   if mesa>0.0 {
      ;; Tablelands with sheer sides, split by winding canyons.
      def f64 split=_ease(0.03,0.20,abs(_noise(wx/390.0,wz/390.0,37)+0.22*_noise(wx/95.0,wz/95.0,38)))
      def f64 k=(h*0.55+96.0*split*(0.72+0.28*_noise(x/330.0,z/330.0,29)))/19.0
      def f64 f=floor(k)
      h+=mesa*((f+_ease(0.62,0.86,k-f))*19.0-h)
   }
   if _shape_id==7 { h=0.42*h+8.0+_crater(x,z) }
   elif edge>2400.0 { h+=_crater(x,z)*(1.0-0.8*massif) }
   def f64 pillars=_karst(x,z)*(1.0-range)*(1.0-mesa)*(1.0-massif)
   if pillars>0.0 {
      ;; A flooded lowland with stone towers standing in it.
      h+=pillars*(-6.0+0.28*(h-low)+5.0*_noise(x/75.0,z/75.0,92)-h)
      ;; Filter out unresolved spires instead of turning a single
      ;; surviving sample into a pyramid hundreds of metres across.
      def f64 resolved=1.0-_ease(6.0,36.0,spacing)
      h+=pillars*(resolved>0.0 ? resolved*_towers(x,z) : 0.0)
   }
   ;; Rivers follow the zero line of one slow noise and cut their own valley,
   ;; a gorge where they cross high ground.
   def f64 course=abs(_noise(wx/1050.0,wz/1050.0,31)+0.16*_noise(wx/210.0,wz/210.0,32))
   def f64 valley=(1.0-_ease(0.012,0.13-0.05*range,course))*(1.0-0.25*range)*(1.0-0.96*massif)
   if valley>0.0 && h>SEA-5.0 { h+=valley*(SEA-5.0-h) }
   ;; Land runs out in plains before the beach; one coast in three keeps its
   ;; height and breaks off in cliffs.
   def f64 out=_shape_id==3 || _shape_id>=5 ? 0.0 : _far(x,z)
   def f64 shore=out>0.0 ? _shore(x,z) : -1.0
   if shore> -0.22 && h>SEA+3.0 {
      def f64 plain=out*_ease(-0.22,-0.03,shore)*(1.0-_ease(0.10,0.30,_noise(x/2600.0,z/2600.0+3.7,113)))
      h=h+plain*0.86*(SEA+3.0+3.5*(1.0-_ease(-0.12,-0.02,shore))-h)
   }
   def f64 sea=out>0.0 ? out*_ease(-0.02,0.20,shore) : _ocean(x,z)
   if sea>0.0 {
      ;; Shelves, then the deep; the highest ground is left standing as islands.
      def f64 bed=SEA-3.0-62.0*sea*sea+5.0*_noise(x/140.0,z/140.0,106)
      def f64 drown=_ease(0.02,0.55,sea)
      h=h*(1.0-drown)+drown*(bed+high_ground(h-215.0))
   }
   def f64 fire=_volcano(x,z,0)
   if fire>0.0 { h=h*(1.0-_ease(0.0,90.0,fire))+fire }
   if h>SEA { h=SEA+(h-SEA)*_relief }
   if edge<150.0 {
      ;; It rises from there as a slope, never as a step at the threshold.
      h*=_ease(PLAZA+1.0,150.0,edge)
      def f64 most=0.10*(edge-PLAZA)
      if h>most { h=most+(h-most)*_ease(16.0,60.0,edge) }
      elif h< -most { h=(h+most)*_ease(16.0,60.0,edge)-most }
   }
   h
}

fn sea_level(f64 x,f64 z,f64 y=0.0) f64 {
   "Height of the water around a point, far below everything on dry land."
   ;; Use the exact cell centres and rounding of the waterfall mesh.
   ;; Only the wet part is swimmable. A cave or path below a hanging
   ;; sheet stays dry. The existing swimming controller owns ascent.
   def f64 px=(float(_ifloor(x/FINE))+0.5)*FINE,pz=(float(_ifloor(z/FINE))+0.5)*FINE
   def f64 e=_isle(px,pz)
   if e>0.0 && _brook(px,pz,FINE) {
      def f64 top=_stream_top(px,pz,e,FINE)
      if y>=top-FINE-0.2 && y<=top+0.25 { return top }
   } elif e<=0.0 {
      def f64 top=_spill(px,pz,e,FINE)
      if top> -900.0 && y<=top+0.25 && y>=_landing(px,pz)-0.25 { return top }
   }
   def f64 ground=height(x,z)
   if ground<SEA { return SEA }
   ;; Every cave below the sea is flooded. Holes dug by hand stay dry.
   if y>=SEA || ground<SEA+5.0 { return -1000.0 }
   def int i=int(_edit_at.get(_pack(_ifloor(x/FINE),_ifloor((y+0.1-SEA)/FINE),_ifloor(z/FINE)),-1))
   i>=0 && load64(_edits,40*i+24)==0 ? -1000.0 : SEA
}

fn _isle(f64 x,f64 z) f64 {
   ;; How far inside a floating island; zero or less is open air.
   if !_islands || _shape_id==6 { return -1.0 }
   if x*x+z*z<32400.0 { return -1.0 }
   ;; One stands over the river valley west of spawn, with a fall in view.
   def f64 hx=(x+262.0)/74.0,hz=(z+186.0)/60.0,home=hx*hx+hz*hz
   if home<1.6 { return 0.34*(1.0-home)+0.16*_noise(x/52.0,z/52.0,52)+0.06*_noise(x/21.0,z/21.0,56) }
   def f64 e=_noise(x/560.0,z/560.0,51)+0.24*_noise(x/125.0,z/125.0,52)+0.07*_noise(x/34.0,z/34.0,56)-0.38
   if e< -0.08 { return e }
   ;; They keep clear of the high ranges and of volcanoes.
   def f64 range=_ease(-0.10,0.42,_noise(x/2100.0+0.4,z/2300.0+0.3,11))
   def f64 far=x*x+z*z>1210000.0 ? _ease(0.0,0.2,_chain(x,z)) : 0.0
   e-0.8*(range>far ? range : far)-(_volcano(x,z,0)>20.0 ? 0.6 : 0.0)
}

fn _isle_top(f64 x,f64 z,f64 e) f64 {
   162.0+58.0*_noise(x/1500.0,z/1500.0,53)+34.0*_ease(0.0,0.42,e)+7.0*_noise(x/60.0,z/60.0,54)
}

fn _isle_bottom(f64 x,f64 z,f64 e,f64 top) f64 {
   ;; Roots of rock, longest under the middle.
   def f64 root=1.0-abs(_noise(x/33.0,z/33.0,55))
   top-3.0-(e<0.0 ? 0.0 : e)*(70.0+150.0*root*root*root)
}

fn _brook(f64 x,f64 z,f64 cell) bool {
   ;; Streams on the islands; past the rim they fall.
   ;; Some reaches run dry, so not every rim has its fall.
   def f64 hx=x+262.0,hz=z+186.0
   if hx*hx+hz*hz>14000.0 && _noise(x/210.0,z/210.0,59)< -0.10 { return false }
   def f64 wide=0.016*cell
   abs(_noise(x/88.0,z/88.0,58))<(wide<0.060 ? 0.060 : wide)
}

fn _flow(f64 x,f64 z) f64 {
   ;; Across a stream: 0 in the middle, 1 and -1 at its banks. Beds that run
   ;; dry close in slowly.
   def f64 hx=x+262.0,hz=z+186.0,wet=hx*hx+hz*hz>14000.0 ? _ease(-0.10,0.02,_noise(x/210.0,z/210.0,59)) : 1.0
   def f64 v=_vein(x,z)/(0.004+0.058*wet)
   wet<=0.0 || v>9.0 ? 9.0 : (v< -9.0 ? -9.0 : v)
}

fn _pooled(f64 x,f64 z) bool {
   ;; The splash of a fall reaches a few metres past its sheet.
   def f64 e=_isle(x,z)
   if e>0.03 || e< -0.095 { return false }
   abs(_noise(x/88.0,z/88.0,58))<0.095 && _brook(x,z,5.4)
}

;; ---- Falls ----------------------------------------------------------------
;; One rule for the picture, the swimmer and the spray. Water leaves an
;; island only through a cell that touches a stream cell on its rim, level
;; with that stream, and it falls until something stops it.
fn _stream_top(f64 x,f64 z,f64 e,f64 cell) f64 { SEA+float(_ifloor((_isle_top(x,z,e)-SEA)/cell+0.5))*cell }

fn _spill(f64 x,f64 z,f64 e,f64 cell) f64 {
   ;; Top of the water falling through a cell outside the rim, or -1000.
   ;; `e` is its _isle. The slope of that field is never steeper than a
   ;; tenth per metre, so most of the open air is ruled out at once.
   if e>0.0 || e< -0.11*cell { return -1000.0 }
   mut f64 top= -1000.0
   for k in range(4) {
      def f64 nx=x+(k==0 ? cell : (k==1 ? -cell : 0.0)),nz=z+(k==2 ? cell : (k==3 ? -cell : 0.0)),n=_isle(nx,nz)
      if n>0.0 && _brook(nx,nz,cell) {
         def f64 t=_stream_top(nx,nz,n,cell)
         if t>top { top=t }
      }
   }
   top
}

fn _landing(f64 x,f64 z) f64 {
   def f64 land=height(x,z)
   SEA+float(_ifloor(((land>SEA ? land : SEA)-SEA)/FINE+0.5))*FINE
}

fn cascade(f64 x,f64 z) f64 {
   "Where falling water lands at a point, or -1000."
   def f64 px=(float(_ifloor(x/FINE))+0.5)*FINE,pz=(float(_ifloor(z/FINE))+0.5)*FINE
   def f64 top=_spill(px,pz,_isle(px,pz),FINE)
   if top< -900.0 { return -1000.0 }
   def f64 foot=_landing(px,pz)
   foot>=top ? -1000.0 : foot
}

fn _surface(f64 x,f64 z,f64 h,f64 slope,bool sky,f64 cell) int {
   ;; The plane of the model studio is a clean pale plate.
   if _shape_id==6 { return PALE }
   if !sky && h<SEA+1.3 { return SAND }
   if !sky {
      def f64 fire=_volcano(x,z,0)
      if fire>0.0 {
         if _volcano(x,z,1)>0.5 { return LAVA }
         if fire>(cell>1.5 ? 31.0 : 24.0+14.0*_unit(int(x*2.0),int(z*2.0),47)) { return BASALT }
      }
   }
   ;; Borders between grounds break up into single blocks, close by only:
   ;; far away that is a face for every cell and nothing to see.
   def f64 stray=cell>1.5 ? 0.0 : 0.075*(_unit(int(x*2.0),int(z*2.0),46)-0.5)
   def f64 dry=_dryness(x,z)+stray,cold=_cold(x,z,sky ? 20.0 : h)+stray
   if slope>1.45 { return dry>0.30 && !sky ? BAND : (!sky && _karst(x,z)>0.5 ? PALE : ROCK) }
   if cold>0.62 { return slope>1.0 ? ROCK : SNOW }
   if dry>0.32 { return RED }
   if dry>0.16 { return DRY }
   if h>210.0 && !sky { return ROCK }
   _noise(x/90.0,z/90.0,45)+2.5*stray>0.12 || dry< -0.35 ? LUSH : GRASS
}

;; ---- Trees ----------------------------------------------------------------
fn _put(ptr cells,int ny,int x,int y,int z,int kind) {
   if x<0 || z<0 || x>=NX || z>=NX || y<1 || y>=ny-1 { return }
   def int i=y*LAYER+z*NX+x
   if load8(cells,i)==0 { store8(cells,kind,i) }
}

fn _rooted(int seed,f64 px,f64 pz,bool sky,f64 dry,f64 woods) f64 {
   ;; Ground height where a tree stands, or -100000 where none does.
   def f64 dense=dry>0.30 ? 0.03 : (dry>0.16 ? woods*0.35 : woods)
   if _shape_id==6 || float((seed>>16)&1023)/1023.0>dense*_woods { return -100000.0 }
   if abs(px)<PLAZA+12.0 && abs(pz)<PLAZA+12.0 { return -100000.0 }
   if sky {
      def f64 e=_isle(px,pz)
      return e<0.05 || _brook(px,pz,2.8) ? -100000.0 : _isle_top(px,pz,e)
   }
   def f64 h=height(px,pz)
   if h<SEA+2.2 || h>205.0 || _volcano(px,pz,0)>12.0 { return -100000.0 }
   if abs(height(px+1.5,pz)-h)>1.7 || abs(height(px,pz+1.5)-h)>1.7 { return -100000.0 }
   h
}

def f64 PACE=6.0 ; metres between the places a tree may take

fn _planted(int i,int j,bool sky) int {
   ;; Which model stands in a cell of the planting grid, -1 for none, with
   ;; its metre column and the ground under it packed below.
   def int seed=_mix(i,j,61)
   def int mx=int(float(i)*PACE)+1+(seed&3),mz=int(float(j)*PACE)+1+((seed>>8)&3)
   def f64 px=float(mx),pz=float(mz),dry=_dryness(px,pz)
   def f64 woods=0.30+0.75*_noise(px/240.0,pz/240.0,62),h=_rooted(seed,px,pz,sky,dry,woods)
   if h< -90000.0 { return -1 }
   def f64 cold=_cold(px,pz,sky ? 20.0 : h)
   if cold>0.95 { return -1 }
   def int model=flora.pick(seed,cold,dry,woods,_noise(px/90.0,pz/90.0,45))
   ;; A whole metre at or under the ground, so every level sets it alike.
   (model<<24)|((seed&3)<<20)|(((seed>>8)&3)<<16)|(_ifloor(h-SEA)&0xffff)
}

fn _leaf(int i,int j,int model) int {
   def int seed=_mix(i,j,61),kind=model/10
   if kind==flora.SPRUCE { return PINE+((seed>>11)&1) }
   if kind==flora.CACTUS { return PINE }
   if kind==flora.ACACIA { return OAK }
   def f64 px=float(i)*PACE,pz=float(j)*PACE
   _noise(px/310.0,pz/310.0,63)>0.16 ? (((seed>>9)&3)==0 ? MAPLE : AMBER) : OAK
}

fn _snowy(int i,int j,int foot,bool sky) bool { _cold(float(i)*PACE,float(j)*PACE,sky ? 20.0 : float(foot)+SEA)>0.56 }

fn _trees(ptr cells,ptr cols,f64 cell,f64 wx,f64 wz,int base,int ny,bool sky,bool plan) f64 {
   ;; Stamp the models that reach into this chunk. `plan` only returns the
   ;; highest crown, before the grid is sized.
   def f64 span=float(CH)*cell,far=flora.MARGIN+cell
   def int i0=_ifloor((wx-far)/PACE),i1=_ifloor((wx+span+far)/PACE)
   def int j0=_ifloor((wz-far)/PACE),j1=_ifloor((wz+span+far)/PACE)
   def int mip=cell<0.8 ? 0 : 1,side=flora.WIDE>>mip,one=mip==0 ? 2 : 1
   ;; This chunk's first cell in cells of the model.
   def int gx=_ifloor(wx/cell+0.5)-1,gz=_ifloor(wz/cell+0.5)-1
   mut f64 highest= -100000.0
   mut int j=j0
   while j<=j1 {
      mut int i=i0
      while i<=i1 {
         def int spot=_planted(i,j,sky),ti=i
         i+=1
         if spot<0 { continue }
         def int model=spot>>24,foot=((spot&0xffff)^0x8000)-0x8000
         def int mx=int(float(ti)*PACE)+1+((spot>>20)&3),mz=int(float(j)*PACE)+1+((spot>>16)&3)
         def f64 top=float(foot)+SEA+flora.top(model)+1.0
         if top>highest { highest=top }
         if plan { continue }
         def int leaf=_leaf(ti,j,model),crest=_snowy(ti,j,foot,sky) ? SNOW : leaf
         def int ox=mx*one-side/2-gx,oz=mz*one-side/2-gz,oy=foot*one-base
         def ptr grid=flora.code(model,mip)
         def int y1=flora.high(model)>>mip
         def int x0=ox<0 ? -ox : 0,x1=ox+side>NX ? NX-ox : side,z0=oz<0 ? -oz : 0,z1=oz+side>NX ? NX-oz : side
         if x0>=x1 || z0>=z1 { continue }
         mut int y=0
         while y<=y1 {
            def int at=y+oy
            if at<1 || at>=ny-1 { y+=1 continue }
            mut int z=z0
            while z<z1 {
               def ptr row=grid+(y*side+z)*side
               def int to=at*LAYER+(z+oz)*NX+ox
               mut int x=x0
               while x<x1 {
                  def int c=load8(row,x)
                  if c!=0 && load8(cells,to+x)==0 { store8(cells,c==1 ? BARK : (c==3 ? crest : leaf),to+x) }
                  x+=1
               }
               z+=1
            }
            y+=1
         }
         ;; Shade under the crown, off to the side away from the sun.
         if _heights>=0 { continue }
         def int off=mip==0 ? 3 : 1,mid=(flora.low(model)+flora.high(model))/2>>mip
         mut int z=z0
         while z<z1 {
            mut int x=x0
            while x<x1 {
               def int cx=x+ox+off,cz=z+oz-off
               if cx<NX && cz>=0 && (load8(grid,(mid*side+z)*side+x)!=0 || load8(grid,((mid+y1)/2*side+z)*side+x)!=0) { tri.write_f(cols,4*LAYER+cz*NX+cx,1.0) }
               x+=1
            }
            z+=1
         }
      }
      j+=1
   }
   highest
}

;; ---- Meshing --------------------------------------------------------------
fn _solid(ptr cells,int i) int {
   def int k=load8(cells,i)
   k!=0 && k!=WATER && k!=WATER+1 && k!=FALLS ? 1 : 0
}

fn _depth(ptr cols,int c) int {
   ;; Water over a column in four steps; islands and caves count as shallow.
   def f64 d=SEA-tri.read_f(cols,c)
   d<1.0 ? 0 : (d<3.2 ? 1 : (d<7.5 ? 2 : 3))
}

fn _sound(ptr cols,int x,int z) f64 {
   ;; Depth of the open water at a cell corner; zero at a bank or in a cave.
   def int c=z*NX+x
   def f64 d=SEA-0.25*(tri.read_f(cols,c)+tri.read_f(cols,c+1)+tri.read_f(cols,c+NX)+tri.read_f(cols,c+NX+1))
   tri.read_f(cols,c)>SEA+4.0 ? 1.2 : d
}

fn _pool(ptr cols,int c,int i,int j) int { (_depth(cols,c)+_depth(cols,c+i)+_depth(cols,c+j)+_depth(cols,c+i+j)+1)/4 }

fn _shade_of(ptr cols,int e,int base,f64 cell,bool sky) int {
   ;; 0 to 2 under open sky, 3 to 6 deeper and deeper underground.
   def int y=e/LAYER,c=e%LAYER
   def int t=int(tri.read_f(cols,LAYER+c))-base
   if y>=t {
      def int s=int(tri.read_f(cols,3*LAYER+c))
      if y<=t+1 && tri.read_f(cols,4*LAYER+c)>0.0 { return s<2 ? s+1 : 2 }
      return s
   }
   ;; The underside of an island still sees the whole horizon.
   if sky { return 3 }
   def f64 deep=float(t-y)*cell
   ;; Halls and arches stand open to the side, so daylight reaches in.
   def int most=tri.read_f(cols,5*LAYER+c)>0.5 ? 4 : 6
   def int s=deep<2.0 ? 2 : (deep<5.0 ? 3 : (deep<9.0 ? 4 : (deep<15.0 ? 5 : 6)))
   s>most && deep<34.0 ? most : s
}

fn _paint(int kind,int face,int shade,int dark,f64 haze) int {
   def int c=load32(_palette,4*kind)
   def f64 plain=face==0 ? 0.70 : (face==1 ? 0.86 : (face==2 ? 0.52 : (face==3 ? 1.0 : (face==4 ? 0.76 : 0.93))))
   ;; Turf and snow keep their colour over an edge, and water has its own light.
   def bool turf=(kind>=GRASS && kind<=LUSH) || kind==SNOW
   def bool wet=kind==WATER || kind==WATER+1 || kind==FALLS
   def f64 sun=wet ? 1.0 : (turf && face!=2 ? 0.42+0.58*plain : plain)
   if kind==FALLS { return 0xff000000|(85*dark) }
   if wet && dark>0 {
      ;; Corner depth: from the turquoise of the shallows to deep blue.
      def f64 q=float(dark)/3.0
      def int r=int(118.0+(18.0-118.0)*q),g=int(214.0+(74.0-214.0)*q),b=int(201.0+(128.0-201.0)*q)
      return 0xff000000|(int(float(b)*(1.0-haze)+haze*226.0)<<16)|(int(float(g)*(1.0-haze)+haze*201.0)<<8)|int(float(r)*(1.0-haze)+haze*178.0)
   }
   def f64 sky=shade==0 ? 1.0 : (shade==1 ? 0.80 : (shade==2 ? 0.66 : (shade==3 ? 0.50 : (shade==4 ? 0.37 : (shade==5 ? 0.29 : 0.24)))))
   def f64 light=kind==GLOW || kind==LAVA || wet ? 1.0 : sun*sky*(1.0-0.15*float(dark))
   ;; Shadow and distance both lean towards the sky's blue.
   def f64 cool=kind==GLOW || kind==LAVA || wet ? 0.0 : (1.0-sky)*0.05
   def f64 k=light*(1.0-haze)
   def int r=int(float(c&255)*k+haze*178.0)
   def int g=int(float((c>>8)&255)*k+haze*201.0+cool*60.0)
   def int b=int(float((c>>16)&255)*k+haze*226.0+cool*160.0)
   0xff000000|((b>255 ? 255 : b)<<16)|((g>255 ? 255 : g)<<8)|(r>255 ? 255 : r)
}

fn _corner_at(ptr out,int i,int axis,f64 d,f64 u,f64 v,int color,f64 n,int kind,int shade) {
   _=store_vertex64_typed(out,i,axis==0 ? d : (axis==1 ? v : u),axis==0 ? u : (axis==1 ? d : v),axis==0 ? v : (axis==1 ? u : d),
      float(kind),float(shade),color,0,axis==0 ? n : 0.0,axis==1 ? n : 0.0,axis==2 ? n : 0.0)
}

;; Flood empty cells from crystals. Seed all sources before expanding so
;; each cell enters the queue once, even in a room built entirely of lamps.
;; Reuse the cave lattice for the queue on typical chunks.
fn _lighting(ptr cells,ptr field,int ny,ptr job,int base,int half) ptr {
   def int count=ny*LAYER
   def ptr light=cells+TALL*LAYER
   mut ptr queue=field
   def int capacity=4*100*(TALL/4+2)
   mut int n=0
   for i in range(count) {
      if load8(cells,i)!=GLOW && load8(cells,i)!=LAVA { continue }
      if n==0 {
         memset(light,0,count)
         if count>capacity {
            queue=malloc(4*count)
            if !queue { return 0 }
         }
      }
      store32(queue,i,4*n) store8(light,7,i) n+=1
   }
   def ptr edits=load64(job,112)
   def int changes=edits ? load64(edits,0) : 0
   if n==0 && changes==0 { return 0 }
   mut int head=0
   ;; Hand light from a neighbouring edited chunk to the nearest free
   ;; halo cell. The queue is ordered by strength, so every cell is
   ;; visited at most once even if two crystal fields overlap.
   mut int strength=7
   while strength>0 {
      if strength<7 {
         for i in range(changes) {
            def int at=16+40*i
            if (load64(edits,at+24)!=GLOW && load64(edits,at+24)!=LAVA) || load64(edits,at+32)!=half { continue }
            def int x=load64(edits,at)-load64(job,8)*CH+1,z=load64(edits,at+16)-load64(job,16)*CH+1
            def int y=load64(edits,at+8)-base
            if y<0 || y>=ny { continue }
            def int a=x<0 ? 0 : (x>=NX ? NX-1 : x),b=z<0 ? 0 : (z>=NX ? NX-1 : z)
            if abs(a-x)+abs(b-z)!=7-strength { continue }
            def int e=y*LAYER+b*NX+a
            if load8(cells,e)!=0 || (n>0 && load8(light,e)!=0) { continue }
            if n==0 {
               memset(light,0,count)
               if count>capacity {
                  queue=malloc(4*count)
                  if !queue { return 0 }
               }
            }
            store32(queue,e,4*n) store8(light,strength,e) n+=1
         }
      }
      def int stop=n
      while head<stop {
         def int at=load32(queue,4*head),power=strength-1
         head+=1
         if power<=0 { continue }
         for k in range(6) {
            def int stride=k<2 ? 1 : (k<4 ? NX : LAYER)
            def int dim=k<4 ? NX : ny
            def int coord=(at/stride)%dim
            if (k&1)==0 ? coord==0 : coord==dim-1 { continue }
            def int e=at+((k&1)==0 ? -stride : stride)
            if load8(light,e)!=0 || load8(cells,e)!=0 { continue }
            store32(queue,e,4*n) store8(light,power,e) n+=1
         }
      }
      strength-=1
   }
   if n==0 { return 0 }
   if queue!=field { free(queue) }
   light
}

fn _sweep(ptr job,ptr cells,ptr cols,ptr mask,ptr light,int ny,int base,f64 cell,f64 haze,bool sky,int quads,ptr collider) int {
   ;; Derive both stencils in a single traversal. Merge the collision
   ;; stencil independently so shading and material seams stay walkable.
   mut ptr hull=0
   def ptr visual=mask,solid_mask=mask+4*TALL*NX
   mut int faces=0
   def ptr out=load64(job,64),idx=load64(job,72)
   def f64 floor_y=SEA+float(base)*cell
   ;; Contact shading is finer than a pixel on the far levels.
   def bool fine=cell<1.5
   mut f64 bottom=load32_f32(job,120),top=load32_f32(job,124)
   mut int axis=0
   while axis<3 {
      def int sd=axis==0 ? 1 : (axis==1 ? LAYER : NX)
      def int su=axis==0 ? LAYER : (axis==1 ? NX : 1)
      def int sv=axis==0 ? NX : (axis==1 ? 1 : LAYER)
      def int nd=axis==1 ? ny-2 : CH
      def int nu=axis==0 ? ny-2 : CH
      def int nv=axis==2 ? ny-2 : CH
      mut int side=0
      while side<2 {
         def int step=side==1 ? sd : -sd
         mut int d=1
         while d<=nd {
            mut int found=0,solids=0
            mask=visual hull=0
            def bool rim=axis!=1 && d==(side==1 ? CH : 1)
            mut int v=0
            while v<nv {
               mut int at=d*sd+su+(v+1)*sv
               mut int u=0
               while u<nu {
                  if axis==2 && !rim && (u&15)==0 && simd.u8x16_cmpeq_mask_ptr(cells+at,cells+at+step)==65535 {
                     memset(mask+4*(u+nu*v),0,64)
                     if collider { memset(solid_mask+4*(u+nu*v),0,64) }
                     at+=16 u+=16
                     continue
                  }
                  def int kind=load8(cells,at)
                  mut int key=0
                  if kind==0 {
                     ;; The surface seen from below, where one can swim.
                     if fine && axis==1 && side==0 && (load8(cells,at+step)==WATER || load8(cells,at+step)==WATER+1) { key=0x100000|(WATER+1) }
                  } else {
                     def int e=at+step,next=load8(cells,e)
                     def bool wet=kind==WATER || kind==WATER+1 || kind==FALLS
                     mut bool open=wet ? next==0 && (axis!=1 || side==1) : (next==0 || next==WATER || next==WATER+1 || next==FALLS)
                     ;; Chunk edges get a buried hem, so a neighbour drawn
                     ;; with larger cells never shows a crack.
                     mut int hem=0
                     if !open && rim && !wet {
                        def int t=int(tri.read_f(cols,LAYER+at%LAYER))-base
                        def int y=at/LAYER
                        open=y<t && y>=t-2
                        if open { hem=HEM }
                     }
                     if open {
                        mut int ao=0
                        if fine && !wet && next==0 {
                           def int a=_solid(cells,e-su),b=_solid(cells,e+su),c=_solid(cells,e-sv),f=_solid(cells,e+sv)
                           def int p=a+c==2 ? 3 : a+c+_solid(cells,e-su-sv)
                           def int q=b+c==2 ? 3 : b+c+_solid(cells,e+su-sv)
                           def int r=b+f==2 ? 3 : b+f+_solid(cells,e+su+sv)
                           def int s=a+f==2 ? 3 : a+f+_solid(cells,e-su+sv)
                           ao=p|(q<<2)|(r<<4)|(s<<6)
                        }
                        ;; Four shoreline edges for water, otherwise the
                        ;; light level just outside this face.
                        mut int detail=light ? load8(light,e) : 0
                        if wet && kind!=FALLS && axis==1 {
                           ;; Depth at the four corners shades the water smoothly.
                           def int c=at%LAYER
                           ao=_pool(cols,c,-NX,-1)|(_pool(cols,c,NX,-1)<<2)|(_pool(cols,c,NX,1)<<4)|(_pool(cols,c,-NX,1)<<6)
                        }
                        if wet && fine && axis==1 {
                           detail=_solid(cells,at-1)|(_solid(cells,at+1)<<1)|(_solid(cells,at-NX)<<2)|(_solid(cells,at+NX)<<3)
                        }
                        if kind==FALLS && fine && axis!=1 {
                           ;; The last rows over the ground froth: 3 at the foot, 0 above.
                           mut int k=1
                           while k<4 && at-k*LAYER>=0 && load8(cells,at-k*LAYER)==FALLS { k+=1 }
                           def int low=4-k,up=low>0 ? low-1 : 0
                           ao=axis==0 ? low|(up<<2)|(up<<4)|(low<<6) : low|(low<<2)|(up<<4)|(up<<6)
                        }
                        key=hem|0x100000|(detail<<21)|kind|(ao<<8)|((kind==FALLS ? 0 : _shade_of(cols,e,base,cell,sky))<<16)
                     }
                  }
                  if collider {
                     def int hit=key!=0 && (key&HEM)==0 && kind!=0 && kind!=WATER && kind!=WATER+1 && kind!=FALLS ? 1 : 0
                     store32(solid_mask,hit,4*(u+nu*v))
                     solids+=hit
                  }
                  if key!=0 { found+=1 }
                  store32(mask,key,4*(u+nu*v))
                  at+=su u+=1
               }
               v+=1
            }
            while true {
               v=0
               while found>0 && v<nv {
                  mut int u=0
                  while u<nu {
                     def int key=load32(mask,4*(u+nu*v))
                     if key==0 { u+=1 continue }
                     def int ao=(key>>8)&255
                     def int p=ao&3,q=(ao>>2)&3,r=(ao>>4)&3,s=(ao>>6)&3
                     ;; Corner shading may only stretch along its even direction.
                     ;; Open water only merges where it is deep: its colour is its depth.
                     def bool lake=!hull && !sky && axis==1 && side==1 && (key&255)==WATER
                     def bool whole=!lake || ao==255 || tri.read_f(cols,(u+1)*NX+v+1)>SEA+4.0
                     def bool wide=whole && p==q && r==s,high=whole && p==s && q==r
                     mut int w=1
                     mut int h=1
                     if wide { while u+w<nu && load32(mask,4*(u+w+nu*v))==key { w+=1 } }
                     if high {
                        while v+h<nv {
                           mut int k=0
                           while k<w && load32(mask,4*(u+k+nu*(v+h)))==key { k+=1 }
                           if k<w { break }
                           h+=1
                        }
                     }
                     mut int j=0
                     while j<h { memset(mask+4*(u+nu*(v+j)),0,4*w) found-=w j+=1 }
                     if hull && faces>=QUADS { return quads }
                     if !hull && quads>=QUADS {
                        if !collider { return quads }
                        ;; Still finish the independent collision mesh.
                        u+=w continue
                     }
                     def f64 lift=axis==1 ? floor_y : 0.0
                     def f64 du=axis==0 ? floor_y+cell : 0.0,dv=axis==2 ? floor_y+cell : 0.0
                     ;; Merged faces meet at T-junctions. A lap of a few millimetres
                     ;; closes the pinholes that rounding opens between them. Every
                     ;; face moves out by as much, so laps end exactly at a corner
                     ;; and none shows as a hairline. The buried hem stays behind.
                     def f64 lap=hull || (key&HEM)!=0 ? 0.0 : 0.006*cell
                     def f64 pd=float(axis==1 ? d+side : d-1+side)*cell+lift+(side==1 ? lap : -lap)
                     def f64 u0=float(u)*cell+du-lap,v0=float(v)*cell+dv-lap
                     def f64 u1=u0+float(w)*cell+2.0*lap,v1=v0+float(h)*cell+2.0*lap
                     if hull { _hull_quad(hull,job,axis,side,pd,u0,v0,u1,v1) }
                     else {
                        def int kind=key&255,shade=(key>>16)&7,face=axis*2+side
                        def f64 n=side==1 ? 1.0 : -1.0
                        def int i=quads*4,info=shade+(((key&~HEM)>>21)<<3)+(load64(job,0)<<7)
                        _corner_at(out,i,axis,pd,u0,v0,_paint(kind,face,shade,p,haze),n,kind,info)
                        _corner_at(out,i+1,axis,pd,u1,v0,_paint(kind,face,shade,q,haze),n,kind,info)
                        _corner_at(out,i+2,axis,pd,u1,v1,_paint(kind,face,shade,r,haze),n,kind,info)
                        _corner_at(out,i+3,axis,pd,u0,v1,_paint(kind,face,shade,s,haze),n,kind,info)
                        if lake {
                           store32(out+64*i,_deep(_sound(cols,v,u),haze),20) store32(out+64*(i+1),_deep(_sound(cols,v,u+w),haze),20)
                           store32(out+64*(i+2),_deep(_sound(cols,v+h,u+w),haze),20) store32(out+64*(i+3),_deep(_sound(cols,v+h,u),haze),20)
                        }
                        def f64 low=axis==0 ? u0 : (axis==1 ? pd : v0)
                        def f64 high=axis==0 ? u1 : (axis==1 ? pd : v1)
                        if low<bottom { bottom=low store32_f32(job,low,120) }
                        if high>top { top=high store32_f32(job,high,124) }
                        ;; Split along the lighter diagonal.
                        def int o=p+r>q+s ? 1 : 0,k=quads*24
                        def int a=i+o,b=i+o+1,c=i+o+2,f=i+((o+3)&3)
                        store32(idx,a,k) store32(idx,side==1 ? b : c,k+4) store32(idx,side==1 ? c : b,k+8)
                        store32(idx,a,k+12) store32(idx,side==1 ? c : f,k+16) store32(idx,side==1 ? f : c,k+20)
                     }
                     if hull { faces+=1 } else { quads+=1 }
                     u+=w
                  }
                  v+=1
               }
               if hull || solids==0 { break }
               mask=solid_mask found=solids hull=collider
            }
            d+=1
         }
         side+=1
      }
      axis+=1
   }
   quads
}

fn _hull_quad(ptr hull,ptr job,int axis,int side,f64 d,f64 u0,f64 v0,f64 u1,f64 v1) {
   def f64 span=float(CH)*FINE
   def f64 ox=float(load64(job,8))*span,oz=float(load64(job,16))*span
   def f64 ax=axis==0 ? d : (axis==1 ? v0 : u0),ay=axis==0 ? u0 : (axis==1 ? d : v0),az=axis==0 ? v0 : (axis==1 ? u0 : d)
   def f64 cx=axis==0 ? d : (axis==1 ? v1 : u1),cy=axis==0 ? u1 : (axis==1 ? d : v1),cz=axis==0 ? v1 : (axis==1 ? u1 : d)
   ;; B follows u from A, D follows v.
   def f64 bx=axis==2 ? cx : ax,by=axis==0 ? cy : ay,bz=axis==1 ? cz : az
   def f64 dx=axis==1 ? cx : ax,dy=axis==2 ? cy : ay,dz=axis==0 ? cz : az
   if side==1 {
      _=tri.add(hull,ax+ox,ay,az+oz,bx+ox,by,bz+oz,cx+ox,cy,cz+oz,MARK)
      _=tri.add(hull,ax+ox,ay,az+oz,cx+ox,cy,cz+oz,dx+ox,dy,dz+oz,MARK)
   } else {
      _=tri.add(hull,ax+ox,ay,az+oz,cx+ox,cy,cz+oz,bx+ox,by,bz+oz,MARK)
      _=tri.add(hull,ax+ox,ay,az+oz,dx+ox,dy,dz+oz,cx+ox,cy,cz+oz,MARK)
   }
}

;; ---- Chunk ----------------------------------------------------------------
fn _caves(ptr cells,ptr cols,ptr field,f64 cell,f64 wx,f64 wz,int base,int ny,ptr dens=0) {
   ;; Two smooth noises on a lattice of four cells; a tunnel runs where both
   ;; are near zero, so passages join up instead of forming closed bubbles.
   ;; The second level keeps only the mouths, which are all it can show.
   def int gx=10,gy=ny/4+2,row=gx*gx
   for y in range(gy) { for z in range(gx) { for x in range(gx) {
            def f64 px=wx+float(x*4-1)*cell,py=SEA+float(base+y*4)*cell,pz=wz+float(z*4-1)*cell
            def int i=2*(y*row+z*gx+x)
            tri.write_f(field,i,_value3(px/19.0,py/12.0,pz/19.0,71)+0.35*_value3(px/7.0,py/6.0,pz/7.0,73))
            tri.write_f(field,i+1,_value3(px/23.0,py/15.0,pz/23.0,77))
         } } }
   for z in range(NX) { for x in range(NX) {
         def int c=z*NX+x
         def f64 h=tri.read_f(cols,c)
         if !_hollow || h<SEA+5.0 { continue }
         def f64 px=abs(wx+(float(x)-0.5)*cell),pz=abs(wz+(float(z)-0.5)*cell)
         if px<PLAZA+15.0 && pz<PLAZA+15.0 { continue }
         ;; On a steep face the shallow mouths of the second level would open
         ;; sideways as rows of black slits that the full caves do not have.
         if cell>FINE && x>0 && z>0 && x<NX-1 && z<NX-1 {
            def f64 fall=abs(tri.read_f(cols,c+1)-tri.read_f(cols,c-1))+abs(tri.read_f(cols,c+NX)-tri.read_f(cols,c-NX))
            if fall>2.4*cell { continue }
         }
         ;; Tunnels stay under the turf except around a mouth.
         def f64 mouth=_ease(0.30,0.50,_noise((wx+float(x)*cell)/60.0,(wz+float(z)*cell)/60.0,79))
         def int t=int(tri.read_f(cols,LAYER+c))-base
         def f64 fx=float(x&3)*0.25,fz=float(z&3)*0.25
         mut int y=int((h-28.0-SEA)/cell)-base
         if y<2 { y=2 }
         while y<t {
            def int i=2*((y/4)*row+(z/4)*gx+x/4)
            def f64 fy=float(y&3)*0.25
            def f64 a=_blend(field,i,2*gx,2*row,fx,fy,fz)
            if abs(a)<(dens ? 0.34 : 0.20) {
               def f64 b=_blend(field,i+1,2*gx,2*row,fx,fy,fz)
               ;; Close every tunnel before the bottom of the built range.
               def f64 depth=h-SEA-float(y+base)*cell
               def f64 room=(0.17+0.05*mouth)*(depth<6.0 ? mouth+(1.0-mouth)*_ease(3.0,6.0,depth) : 1.0)*(1.0-(cell>FINE ? _ease(4.0,9.0,depth) : _ease(16.0,27.0,depth)))
               if dens {
                  ;; How far this spot is from the wall, in cells.
                  def f64 wall=((abs(a)>abs(b) ? abs(a) : abs(b))-room)*9.0/cell
                  def int e=4*(y*LAYER+c)
                  if wall<load32_f32(dens,e) { store32_f32(dens,wall,e) }
               }
               if abs(b)<room && abs(a)<room {
                  store8(cells,y+base<0 ? WATER : 0,y*LAYER+c)
               } elif abs(b)<room+0.05 && depth>7.0 && _mix(x+int(wx/cell),z+int(wz/cell),y+base)%67==0 { store8(cells,GLOW,y*LAYER+c) }
            }
            y+=1
         }
      } }
}

fn _halls(ptr cells,ptr cols,ptr field,f64 cell,f64 wx,f64 wz,int base,int ny,ptr dens=0) {
   ;; Vast passages through the high ground. They keep a roof, so flat land
   ;; stays whole and a cliff or a tower opens into arches and windows.
   def int gx=10,gy=ny/4+2,row=gx*gx
   for y in range(gy) { for z in range(gx) { for x in range(gx) {
            def f64 px=wx+float(x*4-1)*cell,py=SEA+float(base+y*4)*cell,pz=wz+float(z*4-1)*cell
            def int i=2*(y*row+z*gx+x)
            tri.write_f(field,i,_value3(px/52.0,py/37.0,pz/52.0,83)+0.22*_value3(px/17.0,py/13.0,pz/17.0,84))
            tri.write_f(field,i+1,_value3(px/64.0,py/43.0,pz/64.0,87))
         } } }
   for z in range(NX) { for x in range(NX) {
         def int c=z*NX+x
         def f64 wild=tri.read_f(cols,5*LAYER+c)
         if wild<=0.0 { continue }
         def f64 h=tri.read_f(cols,c)
         def int t=int(tri.read_f(cols,LAYER+c))-base
         def f64 fx=float(x&3)*0.25,fz=float(z&3)*0.25
         mut int y=int((h-HALL-SEA)/cell)-base
         if y<2 { y=2 }
         while y<t {
            def int i=2*((y/4)*row+(z/4)*gx+x/4)
            def f64 fy=float(y&3)*0.25,a=abs(_blend(field,i,2*gx,2*row,fx,fy,fz))
            if a<(dens ? 0.40 : 0.30) {
               def f64 b=abs(_blend(field,i+1,2*gx,2*row,fx,fy,fz)),depth=h-SEA-float(y+base)*cell
               def f64 room=0.27*wild*_ease(3.0,9.0,depth)*(1.0-_ease(HALL-22.0,HALL-3.0,depth))
               def int e=y*LAYER+c
               if dens && room>0.0 {
                  def f64 wall=((a>b ? a : b)-room)*22.0/cell
                  if wall<load32_f32(dens,4*e) { store32_f32(dens,wall,4*e) }
               }
               if a<room && b<room {
                  store8(cells,y+base<0 ? WATER : 0,e)
                  ;; Moss on the floors, crystals in the deep walls.
                  def int under=load8(cells,e-LAYER)
                  if under==ROCK || under==SLATE || under==PALE || under==DIRT { store8(cells,y+base<=0 ? SAND : LUSH,e-LAYER) }
               } elif cell<1.5 && b<room+0.035 && a<room+0.035 && depth>12.0 && _mix(x+int(wx/cell),z+int(wz/cell),y+base)%53==0 { store8(cells,GLOW,e) }
            }
            y+=1
         }
      } }
}

fn _blend(ptr f,int i,int sz,int sy,f64 x,f64 y,f64 z) f64 {
   def f64 a=tri.read_f(f,i)+(tri.read_f(f,i+2)-tri.read_f(f,i))*x
   def f64 b=tri.read_f(f,i+sz)+(tri.read_f(f,i+sz+2)-tri.read_f(f,i+sz))*x
   def int j=i+sy
   def f64 c=tri.read_f(f,j)+(tri.read_f(f,j+2)-tri.read_f(f,j))*x
   def f64 d=tri.read_f(f,j+sz)+(tri.read_f(f,j+sz+2)-tri.read_f(f,j+sz))*x
   def f64 lo=a+(b-a)*z,hi=c+(d-c)*z
   lo+(hi-lo)*y
}

fn _field(ptr job,bool sky) int {
   ;; Columns, then cells, then faces: the ground or the islands above it.
   def int level=load64(job,0)
   def f64 cell=FINE*float(1<<level),span=float(CH)*cell
   def f64 wx=float(load64(job,8))*span,wz=float(load64(job,16))*span
   def ptr cells=load64(job,40),cols=load64(job,48)
   def int sea=0
   def ptr edits=load64(job,112)
   def int edit_n=edits ? load64(edits,0) : 0
   def int half=sky ? 1 : 0
   mut int base=0,ny=0
   def bool deep=!sky && level<2 && level>=_sloped_from
   def ptr dens=deep ? load64(job,168) : 0
   def bool cache=!sky && level==0 && !deep && load64(job,136)>0
   def ptr page=cache ? load64(job,128) : 0
   if page {
      base=load64(page,8) ny=load64(page,16)
      for i in range(edit_n) {
         if load64(edits,48+40*i)==0 && load64(edits,24+40*i)>=base+ny-1 { ny=0 break }
      }
      if ny>0 { bricks.restore(page,cells,cols) }
      else { free(page) store64(job,0,128) }
   }
   if ny==0 {
      mut int lo=1000000,hi= -1000000,some=0
      mut bool halls=false
      for z in range(NX) { for x in range(NX) {
            def int c=z*NX+x
            def f64 px=wx+(float(x)-0.5)*cell,pz=wz+(float(z)-0.5)*cell
            mut f64 h= -100000.0
            mut int t= -1000000
            if sky {
               def f64 e=_isle(px,pz)
               if e>0.0 {
                  h=_isle_top(px,pz,e)
                  t=_ifloor((h-SEA)/cell+0.5)
                  def int b=_ifloor((_isle_bottom(px,pz,e,h)-SEA)/cell+0.5)
                  tri.write_f(cols,2*LAYER+c,float(b))
                  if b<lo { lo=b }
                  some+=1
               }
            } else {
               h=height(px,pz)
               t=_ifloor((h-SEA)/cell+0.5)
               if t<lo { lo=t }
               some+=1
            }
            if t>hi { hi=t }
            tri.write_f(cols,c,h) tri.write_f(cols,LAYER+c,float(t))
            tri.write_f(cols,4*LAYER+c,0.0)
            def f64 wild=!sky && level<4 && h>SEA+9.0 ? _wild(px,pz) : 0.0
            tri.write_f(cols,5*LAYER+c,wild)
            if wild>0.0 { halls=true }
         } }
      ;; Edited cells in this pass widen its range.
      for i in range(edit_n) {
         def int at=16+40*i
         if load64(edits,at+32)!=half || (level>0 && load64(edits,at+24)==0) { continue }
         if level==0 && load64(edits,at+24)!=GLOW {
            def int ex=load64(edits,at)-load64(job,8)*CH,ez=load64(edits,at+16)-load64(job,16)*CH
            if ex< -1 || ez< -1 || ex>CH || ez>CH { continue }
         }
         def int y=load64(edits,at+8)>>level
         if y>hi { hi=y }
         if sky && y<lo { lo=y }
         some+=1
      }
      if some==0 { return 0 }
      def bool caves=!sky && level<2
      def bool woods=level<2 && level<_sloped_from
      if !sky {
         if hi<sea { hi=sea }
         ;; The second level only carves cave mouths down to nine metres.
         lo-=level==0 ? DIG_CELLS+6 : (caves ? 11 : 3)
         if halls { lo-=int(HALL/cell)-(level==0 ? DIG_CELLS : 0)+2 }
      }
      if woods {
         def int crown=_ifloor((_trees(cells,cols,cell,wx,wz,0,0,sky,true)-SEA)/cell)+2
         if crown>hi { hi=crown }
      }
      ;; Neighbouring caves must interpolate from the same world-space lattice.
      base=caves || halls ? ((lo-2)& -4) : lo-2
      ny=hi-base+3
      if ny>TALL {
         ;; Lose the buried foot of a very tall chunk, never its top.
         base=(hi+3-TALL+3)& -4 ny=hi-base+3
      }
      memset(cells,0,ny*LAYER)
      for z in range(NX) { for x in range(NX) {
            def int c=z*NX+x,t=int(tri.read_f(cols,LAYER+c))-base
            def f64 h=tri.read_f(cols,c)
            if h< -90000.0 { tri.write_f(cols,3*LAYER+c,0.0) continue }
            def f64 px=wx+(float(x)-0.5)*cell,pz=wz+(float(z)-0.5)*cell
            def int x0=x>0 ? c-1 : c,x1=x<NX-1 ? c+1 : c,z0=z>0 ? c-NX : c,z1=z<NX-1 ? c+NX : c
            mut f64 slope=0.0
            if !sky {
               def f64 a=abs(tri.read_f(cols,x1)-tri.read_f(cols,x0))/(cell*(x0==c || x1==c ? 1.0 : 2.0))
               def f64 b=abs(tri.read_f(cols,z1)-tri.read_f(cols,z0))/(cell*(z0==c || z1==c ? 1.0 : 2.0))
               slope=a>b ? a : b
            }
            mut int top=_surface(px,pz,h,slope,sky,cell)
            ;; Distant forest is a colour: single crowns are smaller than a cell.
            if level>=_sloped_from && !sky && top>=GRASS && top<=LUSH && h>SEA+2.2 && h<205.0 {
               if _unit(int(px/cell),int(pz/cell),64)<0.15+0.9*_noise(px/240.0,pz/240.0,62) {
                  top=_cold(px,pz,h)>0.18 ? PINE : (_noise(px/310.0,pz/310.0,63)>0.16 ? AMBER : OAK)
               }
            }
            ;; Terrain shadow: does the way to the sun pass under higher ground?
            mut f64 sun=0.0
            if level<5 && !sky && (_heights<0 || level>=SKY_LEVELS) {
               mut int k=0
               while k<4 {
                  def f64 r=k==0 ? 2.5 : (k==1 ? 7.0 : (k==2 ? 17.0 : 42.0))
                  ;; Snap probes to the same grid on either side of a chunk
                  ;; boundary. Most near probes already reside in cols.
                  def int shift=_ifloor(r*0.707/cell+0.5)
                  if shift>0 {
                     def f64 sample=x>=shift && z+shift<NX ? tri.read_f(cols,c+shift*(NX-1)) :
                     height(px-float(shift)*cell,pz+float(shift)*cell)
                     def f64 over=sample-h-float(shift)*cell*1.84
                     if over>2.5 { sun=2.0 break }
                     if over>0.0 { sun=1.0 }
                  }
                  k+=1
               }
            }
            tri.write_f(cols,3*LAYER+c,sun)
            def bool mesa=!sky && _dryness(px,pz)>0.24
            def bool turf=top>=GRASS && top<=LUSH || top==SNOW
            mut int bare=t
            for n in [x0,x1,z0,z1] { def int u=int(tri.read_f(cols,LAYER+int(n)))-base if u<bare { bare=u } }
            if sky && _brook(px,pz,cell) { top=WATER }
            ;; Where a fall lands it has worn a pool into level ground; on a
            ;; slope the water runs off between the stones.
            if !sky && level<4 && h>SEA+1.0 && float(t-bare)*cell<(cell>1.1 ? cell+0.1 : 1.1) && _pooled(px,pz) { top=WATER }
            mut int y=sky ? int(tri.read_f(cols,2*LAYER+c))-base : 0
            if y<0 { y=0 }
            def int soil=t-1-(cell<2.0 ? int(1.5/cell) : 1)
            while y<t && y<ny {
               mut int kind=top
               if y<t-1 {
                  ;; Turf hangs down every step it shows; earth is only cut open.
                  if turf && y>=bare { kind=top }
                  elif top==LAVA || top==BASALT { kind=y>=soil ? BASALT : ROCK }
                  elif top==PALE { kind=PALE }
                  elif mesa { kind=BAND+_mix(_ifloor(float(y+base)*cell/3.0),7,81)%4 }
                  elif y>=soil { kind=top==ROCK || top==SNOW ? ROCK : (top==SAND || cell>=2.0 ? top : DIRT) }
                  else { kind=(_ifloor(float(y+base)*cell/5.0)&3)==1 ? SLATE : ROCK }
               } elif top==BAND { kind=BAND+_mix(_ifloor(float(y+base)*cell/3.0),7,81)%4 }
               store8(cells,kind,y*LAYER+c)
               y+=1
            }
            if !sky {
               ;; Sea and rivers; the shallows are lighter.
               y=t
               while y<sea-base { if y>=0 { store8(cells,WATER,y*LAYER+c) } y+=1 }
            }
         } }
      if dens {
         for y in range(ny) {
            def f64 at=(float(y+base)+0.5)*cell+SEA
            for c in range(LAYER) { store32_f32(dens,(tri.read_f(cols,c)-at)/cell,4*(y*LAYER+c)) }
         }
      }
      if caves { _caves(cells,cols,load64(job,104),cell,wx,wz,base,ny,dens) }
      if halls { _halls(cells,cols,load64(job,104),cell,wx,wz,base,ny,dens) }
      if woods { _=_trees(cells,cols,cell,wx,wz,base,ny,sky,false) }
      if cache { store64(job,bricks.pack(cells,cols,base,ny),128) }
   }
   store64(job,base,152)
   ny
}

fn _pass(ptr job,bool sky,int quads,ptr hull) int {
   def int ny=_field(job,sky)
   if ny==0 { return quads }
   def int base=load64(job,152),level=load64(job,0),half=sky ? 1 : 0
   def f64 cell=FINE*float(1<<level)
   def ptr cells=load64(job,40),cols=load64(job,48),mask=load64(job,56)
   def ptr edits=load64(job,112)
   def int edit_n=edits ? load64(edits,0) : 0
   for i in range(edit_n) {
      def int at=16+40*i,kind=load64(edits,at+24)
      if load64(edits,at+32)!=half || (level>0 && kind==0) { continue }
      def int x=(load64(edits,at)>>level)-load64(job,8)*CH+1,z=(load64(edits,at+16)>>level)-load64(job,16)*CH+1
      def int y=(load64(edits,at+8)>>level)-base
      if x<0 || z<0 || x>=NX || z>=NX || y<1 || y>=ny-1 { continue }
      def int e=y*LAYER+z*NX+x
      if kind!=0 { if level==0 || _solid(cells,e)==0 { store8(cells,kind,e) } continue }
      ;; Water over a broken block runs down into the hole.
      def int above=load8(cells,e+LAYER)
      store8(cells,above==WATER || above==WATER+1 ? WATER : 0,e)
   }
   def f64 haze=level<3 ? 0.0 : (level==3 ? 0.07 : (level==4 ? 0.17 : (level==5 ? 0.33 : 0.52)))
   _skyline(job,cells,cols,ny,base,cell,sky)
   def ptr light=level==0 && (!sky || edit_n>0) ? _lighting(cells,load64(job,104),ny,job,base,half) : 0
   def int count=_sweep(job,cells,cols,mask,light,ny,base,cell,haze,sky,quads,hull)
   if level<2 { return count }
   def f64 span=float(CH)*cell
   _grove(job,count,cell,float(load64(job,8))*span,float(load64(job,16))*span,sky,level<<7,haze,level)
}

fn _spot(ptr out,int i,f64 x,f64 y,f64 z,int kind,int info,int color,f64 nx,f64 ny,f64 nz,f64 turf=0.0,f64 wood=0.0) {
   _=store_vertex64_typed(out,i,x,y,z,float(kind),float(info),color,0,nx,ny,nz)
   store32_f32(out+64*i,turf,52) store32_f32(out+64*i,wood,56)
}

fn _tie(ptr idx,int q,int o) {
   ;; Two triangles over four corners, split from corner `o`.
   def int i=4*q,k=24*q
   store32(idx,i+o,k) store32(idx,i+o+1,k+4) store32(idx,i+o+2,k+8)
   store32(idx,i+o,k+12) store32(idx,i+o+2,k+16) store32(idx,i+((o+3)&3),k+20)
}

fn _tone(int kind,f64 light,f64 haze) int {
   def int c=load32(_palette,4*kind)
   def f64 k=light*(1.0-haze)
   0xff000000|(int(float((c>>16)&255)*k+haze*226.0)<<16)|(int(float((c>>8)&255)*k+haze*201.0)<<8)|int(float(c&255)*k+haze*178.0)
}

fn _mingle(int a,int b,f64 k) int {
   mut int out=0xff000000,at=0
   while at<24 { out=out|(int(float((a>>at)&255)*(1.0-k)+float((b>>at)&255)*k)<<at) at+=8 }
   out
}

fn _reach_y(ptr job,f64 low,f64 high) {
   if low<load32_f32(job,120) { store32_f32(job,low,120) }
   if high>load32_f32(job,124) { store32_f32(job,high,124) }
}

fn _sprig(ptr out,ptr idx,int q,ptr f,f64 x,f64 y,f64 z,int kind,int info,f64 haze,int k) {
   ;; A loose spray of leaves over one face of a crown: a card that leans out
   ;; of it. Its corners count from 2 in the turf and wood channels.
   mut f64 px=0.0,py=0.0,pz=0.0,nx=0.0,ny=0.0,nz=0.0
   for c in range(4) {
      def ptr v=f+32*c
      px+=0.25*load32_f32(v,0) py+=0.25*load32_f32(v,4) pz+=0.25*load32_f32(v,8)
      nx+=0.25*load32_f32(v,12) ny+=0.25*load32_f32(v,16) nz+=0.25*load32_f32(v,20)
   }
   def f64 spin=6.2832*_unit(k,3,91),lean=0.45+0.55*_unit(k,5,92),r=0.72+0.38*_unit(k,7,93)
   ;; Two directions along the face, one of them tipped outward.
   def bool flat=abs(ny)>0.8
   mut f64 ax=flat ? 1.0 : -nz,ay=0.0,az=flat ? 0.0 : nx
   def f64 al=1.0/sqrt(ax*ax+az*az+0.0001)
   ax*=al az*=al
   def f64 bx=ny*az-nz*ay,by=nz*ax-nx*az,bz=nx*ay-ny*ax,cs=cos(spin),sn=sin(spin)
   def f64 ux=ax*cs+bx*sn,uy=ay*cs+by*sn,uz=az*cs+bz*sn
   def f64 wx=(bx*cs-ax*sn)*(1.0-0.5*lean)+nx*lean,wy=(by*cs-ay*sn)*(1.0-0.5*lean)+ny*lean,wz=(bz*cs-az*sn)*(1.0-0.5*lean)+nz*lean
   for c in range(4) {
      def f64 u=c==0 || c==3 ? -r : r,v=c<2 ? -0.45*r : 1.25*r
      _spot(out,4*q+c,x+px+ux*u+wx*v,y+py+uy*u+wy*v,z+pz+uz*u+wz*v,kind,info,_paint(kind,ny< -0.45 ? 0 : 3,0,0,haze),nx,ny,nz,
         c==0 || c==3 ? 2.0 : 3.0,c<2 ? 2.0 : 3.0)
   }
   _tie(idx,q,0)
}

fn _bloom(ptr job,int quads,int model,int leaf,int crest,int info,f64 x,f64 y,f64 z,f64 haze,bool coarse) int {
   ;; The rounded skin of a model, for smooth land.
   def ptr out=load64(job,64),idx=load64(job,72)
   mut int q=quads
   if coarse { q=_crown(job,q,model,leaf,crest,info&~SOFT,x,y,z,haze,1,1) }
   mut int part=coarse ? 2 : 0
   while part<3 {
      def int n=flora.net_count(model,part)
      if q+n>QUADS { return q }
      def ptr from=flora.net(model,part)
      for k in range(n) {
         def ptr f=from+128*k
         def int kind=part==0 ? BARK : (load32_f32(f,16)+load32_f32(f,80)>0.5 ? crest : leaf)
         for c in range(4) {
            def ptr v=f+32*c
            def f64 up=load32_f32(v,16),vy=load32_f32(v,4)
            _spot(out,4*q+c,x+load32_f32(v,0),y+(part==0 && vy<0.4 ? vy-3.0 : vy),z+load32_f32(v,8),kind,info,
               _paint(kind,up>0.35 ? 3 : (up< -0.45 ? 0 : 5),0,0,haze),load32_f32(v,12),up,load32_f32(v,20))
         }
         _tie(idx,q,0)
         q+=1
         if part==1 && q<QUADS { _sprig(out,idx,q,f,x,y,z,kind,info,haze,k) q+=1 }
      }
      part+=coarse ? 1 : (part==0 ? 1 : 2)
   }
   _reach_y(job,y-3.0,y+flora.top(model)+1.0)
   q
}

fn _crown(ptr job,int quads,int model,int leaf,int crest,int info,f64 x,f64 y,f64 z,f64 haze,int size,int only=0) int {
   ;; The merged faces of a model, painted as the blocks close by are.
   def int n=flora.face_count(model,size)
   if quads+n>QUADS { return quads }
   def ptr from=flora.faces(model,size),out=load64(job,64),idx=load64(job,72)
   mut int m=0
   for k in range(n) {
      def ptr f=from+36*k
      if only!=0 && load32(f,8)!=only { continue }
      def int axis=load32(f,0),side=load32(f,4),code=load32(f,8),q=quads+m,i=4*q
      m+=1
      def int kind=code==1 ? BARK : (code==3 ? crest : leaf)
      def int color=_paint(kind,axis*2+side,0,load32(f,12),haze)
      def f64 od=axis==0 ? x : (axis==1 ? y : z),ou=axis==0 ? y : (axis==1 ? z : x),ov=axis==0 ? z : (axis==1 ? x : y)
      ;; What stands on the ground reaches into it.
      def f64 du=load32_f32(f,20),dv=load32_f32(f,24)
      def f64 u0=ou+du-(axis==0 && du<0.1 ? 3.0 : 0.0),v0=ov+dv-(axis==2 && dv<0.1 ? 3.0 : 0.0)
      def f64 d=od+load32_f32(f,16),u1=ou+load32_f32(f,28),v1=ov+load32_f32(f,32),s=side==1 ? 1.0 : -1.0
      _corner_at(out,i,axis,d,u0,v0,color,s,kind,info) _corner_at(out,i+1,axis,d,u1,v0,color,s,kind,info)
      _corner_at(out,i+2,axis,d,u1,v1,color,s,kind,info) _corner_at(out,i+3,axis,d,u0,v1,color,s,kind,info)
      store32(idx,i,24*q) store32(idx,side==1 ? i+1 : i+2,24*q+4) store32(idx,side==1 ? i+2 : i+1,24*q+8)
      store32(idx,i,24*q+12) store32(idx,side==1 ? i+2 : i+3,24*q+16) store32(idx,side==1 ? i+3 : i+2,24*q+20)
   }
   _reach_y(job,y-3.0,y+flora.top(model))
   quads+m
}

fn _grows(ptr job,f64 x,f64 y,f64 z,int seed,int model,int leaf,bool snowy) bool {
   ;; Trees near the eye on smooth land are the island's painted ones, grown
   ;; by meadow.glsl. A chunk hands over where they stand: x, y and z, then
   ;; 24 bits: height in quarter metres, species, hue, snow and seed.
   def int n=load64(job,200),kind=model/10
   if n>=TREES { return false }
   def int species=kind==flora.SPRUCE ? 3 : (kind==flora.ACACIA ? 4 : (kind==flora.POPLAR ? 1 : 0))
   def int hue=leaf==AMBER ? 1 : (leaf==MAPLE ? 2+((seed>>20)&1) : 0),half=hue>0 && ((seed>>21)&3)==0 ? 4 : 0
   mut int tall=int(4.0*flora.top(model)*(kind==flora.OAK ? 1.12 : 1.0))
   if tall<14 { tall=14 } if tall>127 { tall=127 }
   def ptr at=load64(job,192)+16*n
   store32_f32(at,x,0) store32_f32(at,y,4) store32_f32(at,z,8)
   store32_f32(at,float(tall|(species<<7)|((hue|half)<<10)|(snowy ? 8192 : 0)|(((seed>>6)&1023)<<14)),12)
   store64(job,n+1,200)
   true
}

fn _grove(ptr job,int quads,f64 cell,f64 wx,f64 wz,bool sky,int info,f64 haze,int level,ptr hull=0) int {
   ;; The trees of the near levels, the same models on the same spots.
   def f64 span=float(CH)*cell
   def int i1=_ifloor((wx+span)/PACE),j1=_ifloor((wz+span)/PACE)
   mut int q=quads,j=_ifloor(wz/PACE)-1
   while j<=j1 {
      mut int i=_ifloor(wx/PACE)-1
      while i<=i1 {
         def int ti=i
         i+=1
         def int seed=_mix(ti,j,61)
         def f64 x=float(int(float(ti)*PACE)+1+(seed&3))-wx,z=float(int(float(j)*PACE)+1+((seed>>8)&3))-wz
         if x<0.0 || z<0.0 || x>=span || z>=span { continue }
         def int spot=_planted(ti,j,sky)
         if spot<0 { continue }
         def int model=spot>>24,foot=((spot&0xffff)^0x8000)-0x8000
         ;; Too small to make out at this distance.
         if level==4 && flora.top(model)<4.0 { continue }
         mut f64 y=float(foot)+SEA
         if !sky {
            def ptr g=load64(job,48)
            def f64 u=x/cell,v=z/cell
            mut f64 land=y
            if level<_sloped_from { land=SEA+cell*tri.read_f(g,LAYER+(int(v)+1)*NX+int(u)+1) }
            else {
               def int c=(int(v)+1)*RIM+int(u)+1
               def f64 r=u-float(int(u)),s=v-float(int(v))
               land=(tri.read_f(g,c)*(1.0-r)+tri.read_f(g,c+1)*r)*(1.0-s)+(tri.read_f(g,c+RIM)*(1.0-r)+tri.read_f(g,c+RIM+1)*r)*s
            }
            ;; It keeps its true height unless the coarse ground left it.
            if y>land+2.5 { y=land+2.5 } elif y<land-1.0 { y=land-1.0 }
         }
         def int leaf=_leaf(ti,j,model)
         if level<SKY_LEVELS {
            if _plants>=0 && (info&SOFT)!=0 && model/10<flora.CACTUS { _shade_round(job,x,z,y,seed,model,cell) }
            else { _canopy(job,x,z,y,model,cell) }
         }
         if hull { _trunk(hull,job,model,x,y,z) }
         def int crest=_snowy(ti,j,foot,sky) ? SNOW : leaf
         if _plants>=0 && (info&SOFT)!=0 && level<SKY_LEVELS && model/10<flora.CACTUS && _grows(job,x,y,z,seed,model,leaf,crest==SNOW) { _reach_y(job,y-3.0,y+1.15*flora.top(model)+1.0) }
         elif (info&SOFT)!=0 && level<4 { q=_bloom(job,q,model,leaf,crest,info,x,y,z,haze,level>=2) }
         else { q=_crown(job,q,model,leaf,crest,info&~SOFT,x,y,z,haze,level<2 ? 0 : level-2) }
      }
      j+=1
   }
   q
}

def int GRID_VERTS=1089
def int GRID_QUADS=1024
def int SAVED=4*GRID_QUADS-GRID_VERTS

fn _grid_face(ptr idx,int q,int a,bool even) {
   def int b=a+33,c=b+1,d=a+1,k=24*q
   store32(idx,even ? a : b,k) store32(idx,even ? b : c,k+4) store32(idx,even ? c : d,k+8)
   store32(idx,even ? a : b,k+12) store32(idx,even ? c : d,k+16) store32(idx,even ? d : a,k+20)
}

fn _depths(ptr job) int {
   ;; The ground, its caves and what was dug as depths under the surface, in
   ;; cells: over 0 inside the rock. Returns the layers.
   def int ny=_field(job,false)
   if ny==0 { return 0 }
   def int base=load64(job,152)
   def ptr edits=load64(job,112),cells=load64(job,40),cols=load64(job,48),dens=load64(job,168)
   def int edit_n=edits ? load64(edits,0) : 0
   for i in range(edit_n) {
      def int at=16+40*i,kind=load64(edits,at+24)
      if load64(edits,at+32)!=0 || load64(job,0)>0 { continue }
      def int x=load64(edits,at)-load64(job,8)*CH+1,z=load64(edits,at+16)-load64(job,16)*CH+1,y=load64(edits,at+8)-base
      if x<0 || z<0 || x>=NX || z>=NX || y<1 || y>=ny-1 { continue }
      ;; What stands on the ground is drawn by itself (_built).
      if y>=int(tri.read_f(cols,LAYER+z*NX+x))-base { continue }
      def int e=y*LAYER+z*NX+x
      store8(cells,kind,e)
      store32_f32(dens,kind!=0 ? 0.7 : -0.7,4*e)
      ;; The rock beside it meets the hole half way.
      for k in range(6) {
         if (k==0 && x==0) || (k==1 && x==NX-1) || (k==2 && z==0) || (k==3 && z==NX-1) { continue }
         def int o=e+(k==0 ? -1 : (k==1 ? 1 : (k==2 ? -NX : (k==3 ? NX : (k==4 ? -LAYER : LAYER)))))
         def f64 d=load32_f32(dens,4*o)
         if d>0.7 { store32_f32(dens,0.7,4*o) } elif d< -0.7 { store32_f32(dens,-0.7,4*o) }
      }
   }
   ;; Lamplight for the caves; the flood uses buffers that are free here.
   if load64(job,0)==0 { store64(job,_lighting(cells,load64(job,104),ny,job,base,0) ? 1 : 0,184) } else { store64(job,0,184) }
   ny
}

def int SPOT=40 ; a corner of the skin: place, normal, tone, turf, wood, true on open ground
def int SPOTS=60000

fn _skin(ptr job,ptr hull,ptr g,int ny,int from,int info,f64 cell) int {
   ;; One skin over ground, cave walls and diggings: a corner in every cell
   ;; the surface runs through, a face over every edge it cuts. Neighbours
   ;; see the same depths, so their edges meet exactly.
   def ptr dens=load64(job,168),cells=load64(job,40),spots=load64(job,176),map=load64(job,56)
   def ptr light=load64(job,184)!=0 ? cells+TALL*LAYER : 0
   def ptr out=load64(job,64),idx=load64(job,72)
   def int base=load64(job,152),W=NX-1
   def f64 span=float(CH)*cell,ox=float(load64(job,8))*span,oz=float(load64(job,16))*span
   mut int q=from,corners=0,y=0
   mut f64 lowest=1000000.0,highest= -1000000.0
   while y<ny-1 {
      def ptr row=map+4*W*W*(y&1),below=map+4*W*W*(1-(y&1))
      mut int any=0
      for z in range(W) { for x in range(W) {
            def int i=y*LAYER+z*NX+x,slot=z*W+x
            store32(row,0x7fffffff,4*slot)
            mut int bits=0
            if load32_f32(dens,4*i)>0.0 { bits=1 }
            if load32_f32(dens,4*i+4)>0.0 { bits=bits|2 }
            if load32_f32(dens,4*(i+NX))>0.0 { bits=bits|4 }
            if load32_f32(dens,4*(i+NX)+4)>0.0 { bits=bits|8 }
            if load32_f32(dens,4*(i+LAYER))>0.0 { bits=bits|16 }
            if load32_f32(dens,4*(i+LAYER)+4)>0.0 { bits=bits|32 }
            if load32_f32(dens,4*(i+LAYER+NX))>0.0 { bits=bits|64 }
            if load32_f32(dens,4*(i+LAYER+NX)+4)>0.0 { bits=bits|128 }
            if bits==0 || bits==255 || corners>=SPOTS { continue }
            mut f64 sx=0.0,sy=0.0,sz=0.0,m=0.0,gx=0.0,gy=0.0,gz=0.0
            mut int solid=0
            for k in range(8) {
               def int o=i+(k&1)+((k>>1)&1)*NX+(k>>2)*LAYER
               def f64 a=load32_f32(dens,4*o),t=a>1.0 ? 1.0 : (a< -1.0 ? -1.0 : a)
               if a>0.0 && solid==0 { solid=load8(cells,o) }
               gx+=(k&1)==0 ? t : -t gz+=((k>>1)&1)==0 ? t : -t gy+=(k>>2)==0 ? t : -t
               for d in range(3) {
                  if ((k>>d)&1)!=0 || ((bits>>k)&1)==((bits>>(k|(1<<d)))&1) { continue }
                  def int e=k|(1<<d)
                  def f64 b=load32_f32(dens,4*(i+(e&1)+((e>>1)&1)*NX+(e>>2)*LAYER)),f=a/(a-b)
                  sx+=float(k&1)+(d==0 ? f : 0.0) sz+=float((k>>1)&1)+(d==1 ? f : 0.0) sy+=float(k>>2)+(d==2 ? f : 0.0)
                  m+=1.0
               }
            }
            def int c=(z+1)*RIM+x+1
            def f64 px=(float(x)-0.5+sx/m)*cell,py=SEA+(float(y+base)+0.5+sy/m)*cell,pz=(float(z)-0.5+sz/m)*cell
            def f64 a=tri.read_f(g,c-1)-tri.read_f(g,c+1),b=tri.read_f(g,c-RIM)-tri.read_f(g,c+RIM),up=2.0*cell
            def f64 steep=(abs(a)+abs(b))/up,under=tri.read_f(g,c)-py
            ;; Close to the land's own height it wears the land's own colours.
            def bool open=under<cell*(0.9+0.8*steep) && under> -cell*(0.9+0.8*steep)
            def ptr v=spots+SPOT*corners
            store32_f32(v,px,0) store32_f32(v,py,4) store32_f32(v,pz,8)
            def f64 l=1.0/sqrt(gx*gx+gy*gy+gz*gz+0.000001),n=1.0/sqrt(a*a+b*b+up*up)
            def f64 nx=open ? a*n : gx*l,ny_=open ? up*n : gy*l,nz=open ? b*n : gz*l
            if open && gx*l*nx+gy*l*ny_+gz*l*nz<0.55 {
               store32_f32(v,gx*l,12) store32_f32(v,gy*l,16) store32_f32(v,gz*l,20)
            } else { store32_f32(v,nx,12) store32_f32(v,ny_,16) store32_f32(v,nz,20) }
            if open {
               store32(v,int(tri.read_f(g,RIMS+c)),24)
               store32_f32(v,tri.read_f(g,2*RIMS+c),28) store32_f32(v,tri.read_f(g,3*RIMS+c),32)
            } else {
               ;; Floors carry soil and moss, walls are the rock they cut.
               store32(v,_tone(gy*l>0.72 && solid==ROCK ? DIRT : (solid==0 ? ROCK : solid),0.92,0.0),24)
               store32_f32(v,0.0,28) store32_f32(v,solid>=BAND && solid<=BAND+3 ? -1.0 : 0.0,32)
            }
            store32(v,open ? 1 : (solid==LAVA ? 2 : 0),36)
            store32(row,corners,4*slot) corners+=1 any+=1
            if py<lowest { lowest=py }
            if py>highest { highest=py }
         } }
      ;; Faces over the edges of the samples in this layer.
      if y>0 {
         for z in range(W) { for x in range(W) {
               def int i=y*LAYER+z*NX+x,slot=z*W+x
               def bool here=load32_f32(dens,4*i)>0.0
               for d in range(3) {
                  if (d!=0 && x==0) || (d!=1 && z==0) || (d==0 && x==CH) || (d==1 && z==CH) { continue }
                  def int o=i+(d==0 ? 1 : (d==1 ? NX : LAYER))
                  if here==(load32_f32(dens,4*o)>0.0) || q>=QUADS { continue }
                  ;; The four corners round the edge, counter-clockwise seen along it.
                  mut int a=0,b=0,c=0,e=0
                  if d==0 { a=load32(below,4*(slot-W)) b=load32(below,4*slot) c=load32(row,4*slot) e=load32(row,4*(slot-W)) }
                  elif d==1 { a=load32(below,4*(slot-1)) b=load32(row,4*(slot-1)) c=load32(row,4*slot) e=load32(below,4*slot) }
                  else { a=load32(row,4*(slot-W-1)) b=load32(row,4*(slot-1)) c=load32(row,4*slot) e=load32(row,4*(slot-W)) }
                  if a>=corners || b>=corners || c>=corners || e>=corners { continue }
                  def ptr va=spots+SPOT*a,vb=spots+SPOT*(d<2 ? (here ? e : b) : (here ? b : e)),vc=spots+SPOT*c,ve=spots+SPOT*(d<2 ? (here ? b : e) : (here ? e : b))
                  def int kinds=load32(va,36)+load32(vb,36)+load32(vc,36)+load32(ve,36)
                  def f64 deep=tri.read_f(g,(z+1)*RIM+x+1)-load32_f32(va,4)
                  def int shade=kinds==4 || deep<1.2 ? 0 : (deep<3.0 ? 1 : (deep<5.0 ? 2 : (deep<8.0 ? 3 : (deep<12.0 ? 4 : (deep<18.0 ? 5 : 6)))))
                  def int lamp=light && kinds<4 ? load8(light,here ? o : i) : 0
                  for k in range(4) {
                     def ptr v=k==0 ? va : (k==1 ? vb : (k==2 ? vc : ve))
                     _spot(out,4*q+k,load32_f32(v,0),load32_f32(v,4),load32_f32(v,8),kinds>6 ? LAVA : LAND,info|shade,load32(v,24),
                        load32_f32(v,12),load32_f32(v,16),load32_f32(v,20),lamp>0 && load32(v,36)==0 ? -float(lamp)/7.0 : load32_f32(v,28),load32_f32(v,32))
                  }
                  _tie(idx,q,abs(load32_f32(va,4)-load32_f32(vc,4))<=abs(load32_f32(vb,4)-load32_f32(ve,4)) ? 0 : 1)
                  if hull {
                     _=tri.add(hull,ox+load32_f32(va,0),load32_f32(va,4),oz+load32_f32(va,8),ox+load32_f32(vb,0),load32_f32(vb,4),oz+load32_f32(vb,8),ox+load32_f32(vc,0),load32_f32(vc,4),oz+load32_f32(vc,8),MARK)
                     _=tri.add(hull,ox+load32_f32(va,0),load32_f32(va,4),oz+load32_f32(va,8),ox+load32_f32(vc,0),load32_f32(vc,4),oz+load32_f32(vc,8),ox+load32_f32(ve,0),load32_f32(ve,4),oz+load32_f32(ve,8),MARK)
                  }
                  q+=1
               }
            } }
      }
      y+=1
   }
   if corners>0 { _reach_y(job,lowest,highest) }
   ;; Crystals stand out of the walls as they are, and flooded caves get a level.
   y=1
   while y<ny-1 {
      for z in range(CH) { for x in range(CH) {
            def int i=y*LAYER+(z+1)*NX+x+1,kind=load8(cells,i)
            if kind==GLOW {
               for k in range(6) {
                  def int o=i+(k==0 ? -1 : (k==1 ? 1 : (k==2 ? -LAYER : (k==3 ? LAYER : (k==4 ? -NX : NX)))))
                  if load32_f32(dens,4*o)>0.0 || q>=QUADS { continue }
                  def int axis=k/2,side=k&1
                  def f64 sx=float(x)*cell,sy=SEA+float(y+base)*cell,sz=float(z)*cell,out_=side==1 ? cell+0.16 : -0.16
                  def f64 d=(axis==0 ? sx : (axis==1 ? sy : sz))+out_,u=axis==0 ? sy : (axis==1 ? sz : sx),v=axis==0 ? sz : (axis==1 ? sx : sy)
                  def f64 s=side==1 ? 1.0 : -1.0,cut_=0.10*cell
                  def int color=_paint(GLOW,k,0,0,0.0),plain=info&~SOFT
                  _corner_at(out,4*q,axis,d,u+cut_,v+cut_,color,s,GLOW,plain) _corner_at(out,4*q+1,axis,d,u+cell-cut_,v+cut_,color,s,GLOW,plain)
                  _corner_at(out,4*q+2,axis,d,u+cell-cut_,v+cell-cut_,color,s,GLOW,plain) _corner_at(out,4*q+3,axis,d,u+cut_,v+cell-cut_,color,s,GLOW,plain)
                  _tie(idx,q,0)
                  if side==0 { store32(idx,4*q+2,24*q+4) store32(idx,4*q+1,24*q+8) store32(idx,4*q+3,24*q+16) store32(idx,4*q+2,24*q+20) }
                  q+=1
               }
            } elif y+base== -1 && kind==WATER && load32_f32(dens,4*(i+LAYER))<=0.0 && tri.read_f(g,(z+1)*RIM+x+1)>SEA+1.5 && q<QUADS {
               def f64 x0=float(x)*cell,z0=float(z)*cell,x1=x0+cell,z1=z0+cell
               _spot(out,4*q,x0,SEA,z0,WATER,(info&~SOFT)|4,_deep(3.0,0.0),0.0,1.0,0.0) _spot(out,4*q+1,x0,SEA,z1,WATER,(info&~SOFT)|4,_deep(3.0,0.0),0.0,1.0,0.0)
               _spot(out,4*q+2,x1,SEA,z1,WATER,(info&~SOFT)|4,_deep(3.0,0.0),0.0,1.0,0.0) _spot(out,4*q+3,x1,SEA,z0,WATER,(info&~SOFT)|4,_deep(3.0,0.0),0.0,1.0,0.0)
               _tie(idx,q,0) q+=1
            }
         } }
      y+=1
   }
   q
}

fn _floor(ptr job,int x,int z,int ny,f64 top) f64 {
   ;; The first ground under the open sky in a column, or the land's height.
   if load64(job,0)>1 || ny==0 { return top }
   def ptr dens=load64(job,168)
   def int base=load64(job,152)
   def f64 cell=FINE*float(1<<load64(job,0))
   mut int y=ny-1
   while y>0 && load32_f32(dens,4*(y*LAYER+(z+1)*NX+x+1))<=0.0 { y-=1 }
   def f64 f=SEA+float(y+1+base)*cell
   f<top-1.6*cell ? f : top
}

fn _slopes(ptr job,int from,ptr hull=0,int tall=0) int {
   ;; Neighbouring meshes sample the same world coordinates on shared edges.
   def int level=load64(job,0)
   def f64 cell=FINE*float(1<<level),span=float(CH)*cell
   def f64 wx=float(load64(job,8))*span,wz=float(load64(job,16))*span
   def f64 haze=level<3 ? 0.0 : (level==3 ? 0.07 : (level==4 ? 0.17 : (level==5 ? 0.33 : 0.52)))
   def ptr g=load64(job,48),out=load64(job,64),idx=load64(job,72)
   def int plain=level<<7,info=plain|(_sloped_from==0 ? SOFT : 0)
   mut int q=from,z=0,x=0
   mut f64 lowest=100000.0
   ;; Filter the raw grid including its normal halo. Shared corners
   ;; receive the same nine samples even when built by different jobs.
   def int width=RIM+2
   def ptr raw=g+8*RIMS
   for j in range(width) { for i in range(width) {
         tri.write_f(raw,j*width+i,_sample(wx+float(i-2)*cell,wz+float(j-2)*cell,cell))
      } }
   def f64 blend=0.32+0.64*_ease(4.0,28.0,cell)
   for j in range(RIM) { for i in range(RIM) {
         def int c=(j+1)*width+i+1
         def f64 centre=tri.read_f(raw,c)
         def f64 cross=tri.read_f(raw,c-1)+tri.read_f(raw,c+1)+tri.read_f(raw,c-width)+tri.read_f(raw,c+width)
         def f64 diag=tri.read_f(raw,c-width-1)+tri.read_f(raw,c-width+1)+tri.read_f(raw,c+width-1)+tri.read_f(raw,c+width+1)
         def f64 h=centre+blend*((2.0*cross+diag)*0.0625-0.75*centre)
         if h<lowest { lowest=h }
         tri.write_f(g,j*RIM+i,h)
      } }
   mut bool share=tall==0
   ;; Colour, meadow and forest at the 33 x 33 corners that are drawn.
   z=1
   while z<RIM-1 {
      x=1
      while x<RIM-1 {
         def int c=z*RIM+x
         def f64 px=wx+float(x-1)*cell,pz=wz+float(z-1)*cell,h=tri.read_f(g,c)
         def f64 a=(tri.read_f(g,c+1)-tri.read_f(g,c-1))/(2.0*cell),b=(tri.read_f(g,c+RIM)-tri.read_f(g,c-RIM))/(2.0*cell)
         def f64 slope=abs(a)>abs(b) ? abs(a) : abs(b)
         mut f64 qx=px,qz=pz
         def int top=_surface(qx,qz,h,slope,false,cell)
         ;; Higher ground towards the sun lays a soft shadow.
         mut f64 shade=0.0
         mut int k=2
         while k<=8 {
            if level>=5 && (x<k || z+k>=RIM) { break }
            def f64 other=x-k>=0 && z+k<RIM ? tri.read_f(g,c+k*(RIM-1)) : _sample(px-float(k)*cell,pz+float(k)*cell,cell)
            def f64 over=(other-h)/(float(k)*cell)-1.72
            if over>shade { shade=over }
            k=k*2
         }
         def f64 light=(0.74+0.26/sqrt(1.0+a*a+b*b))*(1.0-0.34*(shade>0.5 ? 1.0 : 2.0*shade))
         mut int tone=_tone(top==BAND ? BAND+1 : top,light,haze)
         mut f64 turf=top>=GRASS && top<=LUSH ? 1.0 : 0.0,wood=0.0
         if turf>0.0 && h>SEA+2.2 && h<205.0 {
            wood=0.30+0.75*_noise(px/240.0,pz/240.0,62)
            if top==DRY { wood*=0.35 }
            if wood<0.0 { wood=0.0 }
            if slope>1.1 { wood*=0.3 }
            ;; Where crowns stand on their own the ground only darkens.
            if level<=4 { wood*=0.30 }
            def int leaf=_cold(px,pz,h)>0.18 ? PINE : (_noise(px/310.0,pz/310.0,63)>0.16 ? AMBER : OAK)
            tone=_mingle(tone,_tone(leaf,light*0.86,haze),wood>1.0 ? 1.0 : wood)
            turf=1.0-(wood>1.0 ? 1.0 : wood)
         } elif top==BAND || (top==RED && slope>0.7) { wood= -1.0 }
         tri.write_f(g,RIMS+c,float(tone)) tri.write_f(g,2*RIMS+c,turf) tri.write_f(g,3*RIMS+c,wood)
         if top==LAVA { share=false }
         tri.write_f(g,4*RIMS+c,top==LAVA ? 1.0 : 0.0)
         x+=1
      }
      z+=1
   }
   if share {
      store64(job,SAVED,144)
      for row in range(CH+1) { for col in range(CH+1) {
            _ground(g,out,row*33+col,(row+1)*RIM+col+1,col,row,cell,LAND,info,0.0)
         } }
   }
   z=tall>0 ? CH+1 : 1
   while z<=CH {
      x=1
      while x<=CH {
         def int c=z*RIM+x
         ;; Corners in the order of an upward face.
         def f64 ha=tri.read_f(g,c),hb=tri.read_f(g,c+RIM),hc=tri.read_f(g,c+RIM+1),hd=tri.read_f(g,c+1)
         if share { _grid_face(idx,q,(z-1)*33+x-1,abs(ha-hc)<=abs(hb-hd)) }
         else {
            def f64 lava=tri.read_f(g,4*RIMS+c)+tri.read_f(g,4*RIMS+c+RIM)+tri.read_f(g,4*RIMS+c+RIM+1)+tri.read_f(g,4*RIMS+c+1)
            _ground(g,out,4*q,c,x-1,z-1,cell,lava>1.5 ? LAVA : LAND,info,0.0)
            _ground(g,out,4*q+1,c+RIM,x-1,z,cell,lava>1.5 ? LAVA : LAND,info,0.0)
            _ground(g,out,4*q+2,c+RIM+1,x,z,cell,lava>1.5 ? LAVA : LAND,info,0.0)
            _ground(g,out,4*q+3,c+1,x,z-1,cell,lava>1.5 ? LAVA : LAND,info,0.0)
            ;; Fold along the gentler diagonal, so ridges stay ridges.
            _tie(idx,q,abs(ha-hc)<=abs(hb-hd) ? 0 : 1)
         }
         q+=1
         _reach_y(job,ha<hc ? (hb<hd ? (ha<hb ? ha : hb) : (ha<hd ? ha : hd)) : (hb<hd ? (hc<hb ? hc : hb) : (hc<hd ? hc : hd)),
            ha>hc ? (hb>hd ? (ha>hb ? ha : hb) : (ha>hd ? ha : hd)) : (hb>hd ? (hc>hb ? hc : hb) : (hc>hd ? hc : hd)))
         x+=1
      }
      z+=1
   }
   if tall>0 { q=_skin(job,hull,g,tall,q,info,cell) }
   if level<SKY_LEVELS { _roll(job,g,tall) }
   ;; A skirt along each edge covers the seam to a coarser or finer neighbour.
   def f64 hang=1.2*cell+1.0
   mut int k=0
   while k<CH {
      _skirt(g,out,idx,q,RIM+1+k,k,0,RIM+2+k,k+1,0,cell,info,hang,false)
      _skirt(g,out,idx,q+1,(CH+1)*RIM+1+k,k,CH,(CH+1)*RIM+2+k,k+1,CH,cell,info,hang,true)
      _skirt(g,out,idx,q+2,(k+1)*RIM+1,0,k,(k+2)*RIM+1,0,k+1,cell,info,hang,true)
      _skirt(g,out,idx,q+3,(k+1)*RIM+CH+1,CH,k,(k+2)*RIM+CH+1,CH,k+1,cell,info,hang,false)
      q+=4 k+=1
   }
   _reach_y(job,lowest-hang-8.0*cell,lowest)
   if lowest<SEA { q=_sheets(job,g,q,cell,plain,haze) }
   if level<=4 { q=_grove(job,q,cell,wx,wz,false,info,haze,level,hull) }
   if level<EDIT_LEVELS { q=_built(job,q,wx,wz,plain,hull) }
   q
}

fn _ground(ptr g,ptr out,int i,int c,int x,int z,f64 cell,int kind,int info,f64 drop) {
   def f64 a=tri.read_f(g,c-1)-tri.read_f(g,c+1),b=tri.read_f(g,c-RIM)-tri.read_f(g,c+RIM),up=2.0*cell
   def f64 n=1.0/sqrt(a*a+b*b+up*up)
   _spot(out,i,float(x)*cell,tri.read_f(g,c)-drop,float(z)*cell,kind,info,int(tri.read_f(g,RIMS+c)),a*n,up*n,b*n,tri.read_f(g,2*RIMS+c),tri.read_f(g,3*RIMS+c))
}

fn _drop_off(ptr g,int c,f64 cell) f64 {
   def f64 a=abs(tri.read_f(g,c-1)-tri.read_f(g,c+1)),b=abs(tri.read_f(g,c-RIM)-tri.read_f(g,c+RIM))
   def f64 d=0.9*(a>b ? a : b)
   d>8.0*cell ? 8.0*cell : d
}

fn _skirt(ptr g,ptr out,ptr idx,int q,int a,int ax,int az,int b,int bx,int bz,f64 cell,int info,f64 hang,bool flip) {
   ;; The steeper the edge, the further two levels of detail can lie apart.
   _ground(g,out,4*q,a,ax,az,cell,LAND,info,0.0)
   _ground(g,out,4*q+(flip ? 1 : 3),a,ax,az,cell,LAND,info,hang+_drop_off(g,a,cell))
   _ground(g,out,4*q+2,b,bx,bz,cell,LAND,info,hang+_drop_off(g,b,cell))
   _ground(g,out,4*q+(flip ? 3 : 1),b,bx,bz,cell,LAND,info,0.0)
   _tie(idx,q,0)
}

fn _sheets(ptr job,ptr g,int from,f64 cell,int info,f64 haze) int {
   ;; Water lies flat; the ground runs under it, which draws the shore.
   def ptr out=load64(job,64),idx=load64(job,72)
   mut int q=from,z=1
   while z<=CH {
      mut int x=1
      while x<=CH {
         def int c=z*RIM+x
         def f64 a=SEA-tri.read_f(g,c),b=SEA-tri.read_f(g,c+RIM),d=SEA-tri.read_f(g,c+RIM+1),e=SEA-tri.read_f(g,c+1)
         if a<=0.0 && b<=0.0 && d<=0.0 && e<=0.0 { x+=1 continue }
         ;; One long sheet over deep water.
         mut int w=1
         if a>=9.0 && b>=9.0 && d>=9.0 && e>=9.0 {
            while x+w<=CH && SEA-tri.read_f(g,c+w+1)>=9.0 && SEA-tri.read_f(g,c+w+1+RIM)>=9.0 { w+=1 }
         }
         if q>=QUADS { return q }
         def f64 x0=float(x-1)*cell,x1=x0+float(w)*cell,z0=float(z-1)*cell,z1=z0+cell
         _spot(out,4*q,x0,SEA,z0,WATER,info,_deep(a,haze),0.0,1.0,0.0)
         _spot(out,4*q+1,x0,SEA,z1,WATER,info,_deep(b,haze),0.0,1.0,0.0)
         _spot(out,4*q+2,x1,SEA,z1,WATER,info,_deep(d,haze),0.0,1.0,0.0)
         _spot(out,4*q+3,x1,SEA,z0,WATER,info,_deep(e,haze),0.0,1.0,0.0)
         _tie(idx,q,0)
         q+=1 x+=w
         if cell<=4.0 && q<QUADS {
            ;; The same sheet for whoever swims under it.
            _spot(out,4*q,x0,SEA,z0,WATER+1,info,_deep(a,haze),0.0,-1.0,0.0)
            _spot(out,4*q+1,x1,SEA,z0,WATER+1,info,_deep(e,haze),0.0,-1.0,0.0)
            _spot(out,4*q+2,x1,SEA,z1,WATER+1,info,_deep(d,haze),0.0,-1.0,0.0)
            _spot(out,4*q+3,x0,SEA,z1,WATER+1,info,_deep(b,haze),0.0,-1.0,0.0)
            _tie(idx,q,0) q+=1
         }
      }
      z+=1
   }
   _reach_y(job,SEA,SEA)
   q
}

fn _deep(f64 depth,f64 haze) int {
   ;; The depth of the water as its colour; waterFace reads it back.
   mut f64 s=(9.0-depth)/9.0
   if s<0.0 { s=0.0 }
   if s>1.0 { s=1.0 }
   def f64 k=s*s
   0xff000000|(int((128.0+73.0*k)*(1.0-haze)+haze*226.0)<<16)|(int((74.0+140.0*k)*(1.0-haze)+haze*201.0)<<8)|int((18.0+100.0*k)*(1.0-haze)+haze*178.0)
}

fn _built(ptr job,int from,f64 wx,f64 wz,int info,ptr hull=0) int {
   ;; Placed blocks keep their true size at a distance.
   def ptr edits=load64(job,112),out=load64(job,64),idx=load64(job,72)
   def int n=edits ? load64(edits,0) : 0
   mut int q=from
   for i in range(n) {
      def int at=16+40*i,kind=load64(edits,at+24)
      if kind==0 || q+5>QUADS { continue }
      def f64 x=float(load64(edits,at))*FINE-wx,y=SEA+float(load64(edits,at+8))*FINE,z=float(load64(edits,at+16))*FINE-wz
      if x<0.0 || z<0.0 || x>=float(CH)*FINE*float(1<<load64(job,0)) || z>=float(CH)*FINE*float(1<<load64(job,0)) { continue }
      ;; Set into the ground it is one of the blocks there.
      if load64(job,0)<2 && load64(edits,at+32)==0 && y+0.01<SEA+float(_ifloor((height(x+wx+0.5*FINE,z+wz+0.5*FINE)-SEA)/FINE+0.5))*FINE { continue }
      def f64 u=x+FINE,t=y+FINE,w=z+FINE
      def int top=_paint(kind,3,0,0,0.0),sx=_paint(kind,1,0,0,0.0),sz=_paint(kind,5,0,0,0.0)
      _quad_side(out,idx,q,x,t,z,x,t,w,u,t,w,u,t,z,kind,info,top,0.0,1.0,0.0)
      _quad_side(out,idx,q+1,u,y,z,u,t,z,u,t,w,u,y,w,kind,info,sx,1.0,0.0,0.0)
      _quad_side(out,idx,q+2,x,y,w,x,t,w,x,t,z,x,y,z,kind,info,sx,-1.0,0.0,0.0)
      _quad_side(out,idx,q+3,u,y,w,u,t,w,x,t,w,x,y,w,kind,info,sz,0.0,0.0,1.0)
      _quad_side(out,idx,q+4,x,y,z,x,t,z,u,t,z,u,y,z,kind,info,sz,0.0,0.0,-1.0)
      if hull && kind!=WATER {
         _hull_quad(hull,job,1,1,t,z,x,w,u) _hull_quad(hull,job,1,0,y,z,x,w,u)
         _hull_quad(hull,job,0,1,u,y,z,t,w) _hull_quad(hull,job,0,0,x,y,z,t,w)
         _hull_quad(hull,job,2,1,w,x,y,u,t) _hull_quad(hull,job,2,0,z,x,y,u,t)
      }
      _reach_y(job,y,t)
      q+=5
   }
   q
}

fn _quad_side(ptr out,ptr idx,int q,f64 ax,f64 ay,f64 az,f64 bx,f64 by,f64 bz,f64 cx,f64 cy,f64 cz,f64 dx,f64 dy,f64 dz,int kind,int info,int tone,f64 nx,f64 ny,f64 nz) {
   _spot(out,4*q,ax,ay,az,kind,info,tone,nx,ny,nz) _spot(out,4*q+1,bx,by,bz,kind,info,tone,nx,ny,nz)
   _spot(out,4*q+2,cx,cy,cz,kind,info,tone,nx,ny,nz) _spot(out,4*q+3,dx,dy,dz,kind,info,tone,nx,ny,nz)
   _tie(idx,q,0)
}

fn _rafts(ptr job,int from,ptr hull=0) int {
   ;; The floating islands as closed shells: grass above, roots below. Corners
   ;; just outside slide onto the rim, so the outline is a curve.
   def int level=load64(job,0)
   def f64 cell=FINE*float(1<<level),span=float(CH)*cell
   def f64 wx=float(load64(job,8))*span,wz=float(load64(job,16))*span
   def f64 haze=level<3 ? 0.0 : (level==3 ? 0.07 : (level==4 ? 0.17 : (level==5 ? 0.33 : 0.52)))
   def ptr g=load64(job,48),out=load64(job,64),idx=load64(job,72)
   def int plain=level<<7,info=plain|(_sloped_from==0 ? SOFT : 0)
   mut int some=0,z=0,x=0,q=from
   while z<RIM {
      x=0
      while x<RIM {
         def f64 e=_isle(wx+float(x-1)*cell,wz+float(z-1)*cell)
         tri.write_f(g,z*RIM+x,e)
         if e>0.0 { some+=1 }
         x+=1
      }
      z+=1
   }
   if some==0 { return from }
   z=1
   while z<RIM-1 {
      x=1
      while x<RIM-1 {
         def int c=z*RIM+x
         def f64 e=tri.read_f(g,c)
         mut f64 sx=float(x-1)*cell,sz=float(z-1)*cell
         mut f64 top=0.0,low=0.0
         if e>0.0 {
            top=_isle_top(wx+sx,wz+sz,e) low=_isle_bottom(wx+sx,wz+sz,e,top)
         } else {
            mut f64 best=0.0
            mut int bx=0,bz=0,j= -1
            while j<=1 {
               mut int i= -1
               while i<=1 {
                  def f64 o=tri.read_f(g,c+j*RIM+i)
                  if o>best { best=o bx=i bz=j }
                  i+=1
               }
               j+=1
            }
            def f64 k=best>0.0 ? e/(e-best) : 0.0
            sx+=float(bx)*cell*k sz+=float(bz)*cell*k
            top=_isle_top(wx+sx,wz+sz,0.0)-1.0 low=top
         }
         tri.write_f(g,RIMS+c,top) tri.write_f(g,2*RIMS+c,low) tri.write_f(g,3*RIMS+c,sx) tri.write_f(g,4*RIMS+c,sz)
         x+=1
      }
      z+=1
   }
   z=1
   while z<=CH {
      x=1
      while x<=CH {
         def int c=z*RIM+x
         x+=1
         if tri.read_f(g,c)<=0.0 && tri.read_f(g,c+1)<=0.0 && tri.read_f(g,c+RIM)<=0.0 && tri.read_f(g,c+RIM+1)<=0.0 { continue }
         if q+2>QUADS { return q }
         def f64 mx=wx+float(x-2)*cell,mz=wz+float(z-1)*cell
         def int skin=_surface(mx,mz,tri.read_f(g,RIMS+c),0.0,true,cell)
         def f64 turf=skin>=GRASS && skin<=LUSH ? 1.0 : 0.0
         _flake(g,out,idx,q,c,RIMS,true,info,_tone(skin,1.0,haze),turf)
         _flake(g,out,idx,q+1,c,2*RIMS,false,info,_tone(ROCK,0.50,haze),0.0)
         def bool whole=tri.read_f(g,c)>0.0 && tri.read_f(g,c+1)>0.0 && tri.read_f(g,c+RIM)>0.0 && tri.read_f(g,c+RIM+1)>0.0
         def bool brook=level<4 && _isle(mx+0.5*cell,mz+0.5*cell)>0.0 && _brook(mx+0.5*cell,mz+0.5*cell,cell)
         if hull { _stand(hull,job,out+256*q) _stand(hull,job,out+256*(q+1)) }
         if level<SKY_LEVELS && whole {
            def int to=16*((z-1)*CH+x-2)
            def ptr sky=load64(job,160)
            store32_f32(sky,0.5*(tri.read_f(g,2*RIMS+c)+tri.read_f(g,2*RIMS+c+RIM+1))-SEA,to+4)
            store32_f32(sky,0.5*(tri.read_f(g,RIMS+c)+tri.read_f(g,RIMS+c+RIM+1))-SEA,to+8)
            if turf>0.0 && !brook { store32_f32(sky,load32_f32(sky,to+12)+0.2,to+12) }
         }
         _reach_y(job,tri.read_f(g,2*RIMS+c)-4.0*cell,tri.read_f(g,RIMS+c)+2.0)
         q+=2
         ;; The banks are drawn by the shader, so the water covers every cell
         ;; it only touches.
         mut f64 f0=0.0,f1=0.0,f2=0.0,f3=0.0
         mut bool wet=false
         if level<4 && whole && abs(_vein(mx,mz))<0.14+0.03*cell {
            f0=_flow(wx+tri.read_f(g,3*RIMS+c),wz+tri.read_f(g,4*RIMS+c)) f1=_flow(wx+tri.read_f(g,3*RIMS+c+1),wz+tri.read_f(g,4*RIMS+c+1))
            f2=_flow(wx+tri.read_f(g,3*RIMS+c+RIM),wz+tri.read_f(g,4*RIMS+c+RIM)) f3=_flow(wx+tri.read_f(g,3*RIMS+c+RIM+1),wz+tri.read_f(g,4*RIMS+c+RIM+1))
            wet=abs(f0)<1.0 || abs(f1)<1.0 || abs(f2)<1.0 || abs(f3)<1.0 || f0*f3<0.0 && abs(f0)<9.0 && abs(f3)<9.0
         }
         if (wet || brook) && q<QUADS {
            ;; The stream lies in the turf like a ribbon.
            memcpy(out+256*q,out+256*(q-2),256) _tie(idx,q,0)
            for k in range(4) {
               def ptr v=out+256*q+64*k
               store32_f32(v,load32_f32(v,4)+0.05,4) store32_f32(v,float(WATER),12) store32_f32(v,float(plain),16)
               store32(v,_deep(0.8,haze),20)
               ;; Corner k lies at one of the four grid points of the cell.
               def bool right=load32_f32(v,0)>0.5*(tri.read_f(g,3*RIMS+c)+tri.read_f(g,3*RIMS+c+1)),low=load32_f32(v,8)>0.5*(tri.read_f(g,4*RIMS+c)+tri.read_f(g,4*RIMS+c+RIM))
               store32_f32(v,!wet ? 0.0 : (low ? (right ? f3 : f2) : (right ? f1 : f0)),52)
            }
            q+=1
         }
      }
      z+=1
   }
   if level<=3 { q=_curtain(job,q,cell,wx,wz,plain) }
   if level<=4 { q=_grove(job,q,cell,wx,wz,true,info,haze,level,hull) }
   q
}

def f64 OUTLET=4.0 ; metres of the lattice outlets are looked for on

fn _vein(f64 x,f64 z) f64 { _noise(x/88.0,z/88.0,58) }

fn _curtain(ptr job,int from,f64 cell,f64 wx,f64 wz,int info) int {
   ;; The falls of a chunk. A stream leaves its island where its middle line
   ;; crosses the rim: one point, found on one lattice at every level of
   ;; detail, so a fall never changes its shape with the distance.
   def int n=_ifloor(float(CH)*cell/OUTLET+0.5)
   mut int q=from
   for j in range(n) { for i in range(n) {
         def f64 ax=wx+float(i)*OUTLET,az=wz+float(j)*OUTLET
         mut f64 x=ax+0.5*OUTLET,z=az+0.5*OUTLET,a=_vein(x,z)
         if abs(a)>0.14 { continue }
         mut f64 e=_isle(x,z)
         if abs(e)>0.32 { continue }
         mut f64 ex=0.0,ez=0.0,vx=0.0,vz=0.0
         mut bool found=false
         for k in range(8) {
            ex=_isle(x+0.5,z)-_isle(x-0.5,z) ez=_isle(x,z+0.5)-_isle(x,z-0.5)
            vx=_vein(x+0.5,z)-_vein(x-0.5,z) vz=_vein(x,z+0.5)-_vein(x,z-0.5)
            def f64 det=ex*vz-ez*vx
            if abs(det)<0.000002 { break }
            mut f64 dx=(e*vz-a*ez)/det,dz=(a*ex-e*vx)/det
            def f64 far=sqrt(dx*dx+dz*dz)
            if far>3.0 { dx*=3.0/far dz*=3.0/far }
            x-=dx z-=dz
            if abs(x-ax-0.5*OUTLET)>2.0*OUTLET || abs(z-az-0.5*OUTLET)>2.0*OUTLET { break }
            e=_isle(x,z) a=_vein(x,z)
            if abs(e)<0.0005 && abs(a)<0.0005 { found=true break }
         }
         ;; Exactly one lattice cell holds the point.
         if !found || x<ax || z<az || x>=ax+OUTLET || z>=az+OUTLET { continue }
         def f64 l=sqrt(ex*ex+ez*ez),g=sqrt(vx*vx+vz*vz)
         if l<0.0001 || g<0.0001 { continue }
         def f64 ox= -ex/l,oz= -ez/l
         if !_brook(x-ox,z-oz,FINE) || q+420>QUADS { continue }
         mut f64 w=0.100/g
         if w<1.8 { w=1.8 }
         if w>4.6 { w=4.6 }
         q=_ribbon(job,q,x,z,ox,oz,w,wx,wz,info)
      } }
   q
}

fn _ribbon(ptr job,int from,f64 x,f64 z,f64 ox,f64 oz,f64 w,f64 wx,f64 wz,int info) int {
   ;; One fall: it gathers on the island, rolls over the lip, draws in, parts
   ;; into two strands and ends in a round pool. Vertex colour: how near the
   ;; foot (r), where across a strand (g), how near the lip (b).
   def ptr out=load64(job,64),idx=load64(job,72)
   def f64 top=_isle_top(x-ox,z-oz,0.06)+(_sloped_from==0 ? 0.16 : 0.42),px=x+2.5*ox,pz=z+2.5*oz,foot=_landing(px,pz),tall=top-foot
   if tall<6.0 { return from }
   ;; Outward and downward steps of the arc, then the free fall.
   def list run=[-3.6,-1.9,-0.6,0.45,1.15,1.70,2.10,2.35,2.45],down=[0.0,0.0,0.03,0.16,0.55,1.25,2.5,4.4,7.0]
   def int arc=run.len,rows=arc+6
   def f64 tx= -oz,tz=ox
   mut int q=from
   for strand in range(2) {
      ;; A broad strand and a slim one.
      def f64 u0=strand==0 ? -1.0 : 0.24,u1=strand==0 ? 0.24 : 1.0
      for k in range(4) {
         for row in range(rows-1) {
            for face in range(2) {
               for c in range(4) {
                  ;; Corner order: foot, head, head, foot; mirrored for the back.
                  def bool low=c==0 || c==3,left=(c<2)==(face==0)
                  def int r=row+(low ? 1 : 0)
                  def f64 free=r<arc ? 0.0 : float(r-arc+1)/6.0
                  def f64 s_=r<arc ? float(run[r]) : 2.45+0.10*free,d=r<arc ? (float(down[r])<tall-1.0 ? float(down[r]) : tall-1.0) : (tall>8.0 ? 7.0+(tall-7.0)*free : tall-1.0+free)
                  def f64 v=float(k+(left ? 0 : 1))*0.25,part=_ease(2.0,16.0,d)
                  ;; Gathering over the lip, slimmer below, a little wider at the end.
                  def f64 slim=(1.16-0.34*_ease(-3.6,1.0,s_))*(1.0-0.34*_ease(1.0,14.0,d))*(1.0+0.10*free*free)
                  def f64 mid=0.5*(u0+u1),half=0.5*(u1-u0)*(1.0-0.20*part)
                  def f64 bend=2.0*v-1.0,across=(mid*(1.0+0.34*part)+half*bend)*w*slim
                  def f64 round=(1.0-bend*bend)*half*w*slim*0.62*_ease(-0.5,3.0,d)
                  def f64 sway=0.10*w*sin(d*0.16+float(strand)*2.1)*part
                  def f64 gx=x-wx+ox*(s_+round)+tx*(across+sway),gz=z-wz+oz*(s_+round)+tz*(across+sway)
                  ;; Across the arc the face turns from up to outwards; across a
                  ;; strand it is a half round.
                  def f64 lean=_ease(0.0,1.6,d),turn=bend*0.85*_ease(-0.5,3.0,d)
                  mut f64 nx=ox*lean+tx*turn,ny=1.0-lean,nz=oz*lean+tz*turn
                  def f64 m=(face==0 ? 1.0 : -1.0)/sqrt(nx*nx+ny*ny+nz*nz+0.0001)
                  def int near=int(255.0*_ease(tall-3.5,tall,d)),lip=int(255.0*exp(-(d>0.0 ? d : 0.0)/2.4))
                  _spot(out,4*q+c,gx,top-d,gz,FALLS,info,0xff000000|(lip<<16)|(int(255.0*v)<<8)|near,nx*m,ny*m,nz*m)
               }
               _tie(idx,q,0) q+=1
            }
         }
      }
   }
   ;; The pool lies on whatever stops the water.
   mut f64 size=2.3*w
   if size<3.4 { size=3.4 }
   for a in range(18) { for ring in range(4) {
         for c in range(4) {
            def int k=a+(c==0 || c==3 ? 0 : 1),r=ring+(c<2 ? 0 : 1)
            def f64 at=float(k%18)*0.34906585,f=float(r)*0.25,hx=px+cos(at)*size*f,hz=pz+sin(at)*size*f
            mut f64 y=_landing(hx,hz)
            if _sloped_from==0 { y=height(hx,hz) if y<SEA { y=SEA } }
            if y>foot+1.5 { y=foot+1.5 }
            if y<foot-3.0 { y=foot-3.0 }
            _spot(out,4*q+c,hx-wx,y+0.14,hz-wz,FALLS,info,0xff000000,0.0,1.0,0.0,1.0+f)
         }
         _tie(idx,q,0) q+=1
      } }
   _reach_y(job,foot-3.0,top+0.5)
   q
}

fn _flake(ptr g,ptr out,ptr idx,int q,int c,int field,bool up,int info,int tone,f64 turf) {
   def int d=c+RIM+1,b=up ? c+RIM : c+1,e=up ? c+1 : c+RIM
   ;; One normal per facet; islands are far enough for that to read as rock.
   def f64 ux=tri.read_f(g,3*RIMS+d)-tri.read_f(g,3*RIMS+c),uy=tri.read_f(g,field+d)-tri.read_f(g,field+c),uz=tri.read_f(g,4*RIMS+d)-tri.read_f(g,4*RIMS+c)
   def f64 vx=tri.read_f(g,3*RIMS+e)-tri.read_f(g,3*RIMS+b),vy=tri.read_f(g,field+e)-tri.read_f(g,field+b),vz=tri.read_f(g,4*RIMS+e)-tri.read_f(g,4*RIMS+b)
   mut f64 nx=uy*vz-uz*vy,ny=uz*vx-ux*vz,nz=ux*vy-uy*vx
   def f64 l=sqrt(nx*nx+ny*ny+nz*nz)
   if l>0.0001 { nx=nx/l ny=ny/l nz=nz/l } else { nx=0.0 ny=up ? 1.0 : -1.0 nz=0.0 }
   if (ny>0.0)!=up { nx= -nx ny= -ny nz= -nz }
   def int i=4*q
   _spot(out,i,tri.read_f(g,3*RIMS+c),tri.read_f(g,field+c),tri.read_f(g,4*RIMS+c),LAND,info,tone,nx,ny,nz,turf,0.0)
   _spot(out,i+1,tri.read_f(g,3*RIMS+b),tri.read_f(g,field+b),tri.read_f(g,4*RIMS+b),LAND,info,tone,nx,ny,nz,turf,0.0)
   _spot(out,i+2,tri.read_f(g,3*RIMS+d),tri.read_f(g,field+d),tri.read_f(g,4*RIMS+d),LAND,info,tone,nx,ny,nz,turf,0.0)
   _spot(out,i+3,tri.read_f(g,3*RIMS+e),tri.read_f(g,field+e),tri.read_f(g,4*RIMS+e),LAND,info,tone,nx,ny,nz,turf,0.0)
   _tie(idx,q,0)
}

fn _part(ptr job,ptr verts,ptr index,int quads) int {
   ;; Copy the faces out with the water last; returns how many are not water.
   def ptr from=load64(job,64),order=load64(job,72)
   def int saved=load64(job,144),start=saved>0 ? GRID_QUADS : 0
   if saved>0 {
      memcpy(verts,from,GRID_VERTS*64)
      memcpy(index,order,GRID_QUADS*24)
   }
   mut int n=start,dry=0,pass=0
   while pass<2 {
      mut int q=start
      while q<quads {
         def int kind=int(load32_f32(from+256*q,12)+0.5)
         def bool wet=kind==WATER || kind==WATER+1 || kind==FALLS
         if wet==(pass==1) {
            memcpy(verts+256*n-64*saved,from+256*q,256)
            ;; Each mesh counts its corners from zero.
            def int by=4*(q-(pass==1 ? n-dry : n))+(pass==1 ? 0 : saved)
            mut int k=0
            while k<24 { store32(index+24*n,load32(order+24*q,k)-by,k) k+=4 }
            n+=1
         }
         q+=1
      }
      if pass==0 { dry=n }
      pass+=1
   }
   dry
}

fn _work(ptr job) int {
   ;; Worker thread. Touches only its own job and constants.
   def bool near=load64(job,0)==0
   def ptr hull=near ? tri.create(2*QUADS) : 0
   store32_f32(job,1e6,120) store32_f32(job,-1e6,124)
   store64(job,0,144) store64(job,0,200)
   if load64(job,0)<SKY_LEVELS {
      def ptr sky=load64(job,160)
      def f64 mark=float(_tag(load64(job,8),load64(job,16)))
      for i in range(CH*CH) { store32_f32(sky,-1000.0,16*i) store32_f32(sky,9000.0,16*i+4) store32_f32(sky,-1000.0,16*i+8) store32_f32(sky,mark,16*i+12) }
   }
   def bool sloped=load64(job,0)>=_sloped_from
   def int tall=sloped && load64(job,0)<2 ? _depths(job) : 0
   mut int quads=sloped ? _slopes(job,0,hull,tall) : _pass(job,false,0,hull)
   quads=sloped ? _rafts(job,quads,hull) : _pass(job,true,quads,hull)
   if !sloped && load64(job,0)<4 {
      def int level=load64(job,0)
      def f64 cell=FINE*float(1<<level),span=float(CH)*cell
      quads=_curtain(job,quads,cell,float(load64(job,8))*span,float(load64(job,16))*span,level<<7)
   }
   mut ptr tree=0
   if hull {
      ;; Keep only the faces used.
      def int faces=tri.face_count(hull)
      if faces>0 {
         tree=tri.create(faces)
         if tree {
            memcpy(tree+8*tri.face(tree,0),hull+8*tri.face(hull,0),8*tri.triangle*faces)
            tri.write_f(tree,0,float(faces))
            if !tri.build(tree) { tri.destroy(tree) tree=0 }
         }
      }
      tri.destroy(hull)
   }
   mut ptr verts=0,index=0
   mut int dry=0
   if quads>0 {
      verts=malloc(quads*256-64*load64(job,144)) index=malloc(quads*24)
      if verts && index {
         dry=_part(job,verts,index,quads)
      } else { quads=0 }
   }
   store64(job,quads,24) store32(job,dry,4)
   store64(job,verts,80) store64(job,index,88) store64(job,tree,96)
   atom.atomic_store(load64(job,32),1)
   0
}

;; ---- Streaming ------------------------------------------------------------
fn _colors() ptr {
   ;; ABGR
   def list c=[0,0xff8c8a86,0xff6f6b69,0xff4d6b8f,0xff57a26c,0xff5cab96,0xff4d9558,0xffa6d2e2,0xff5a8fd8,
      0xff4a78cf,0xff6ea2de,0xff3f5fae,0xff9cc4e6,0xfff8f4ee,0xff3a4f6b,0xff4b6e3c,0xff5a8148,0xff4c9a5c,
      0xff3f93de,0xff3c55c8,0xffc9d676,0xffc9d676,0xffffe07a,0xff2a7dff,0xff46403f,0xfff4ead2,0xffb4c6cf]
   def ptr p=zalloc(1024)
   for i in range(c.len) { store32(p,int(c[i]),4*i) }
   p
}

fn _open() bool {
   if _nodes { return true }
   def str skin=common.env_trim("NY_TERRAIN_SURFACE")
   if skin=="blocks" { _style=0 _sloped_from=SMOOTH } elif skin!="" { _style=1 _sloped_from=0 }
   if common.env_trim("NY_TERRAIN_SHAPE")!="" { _shape_id=common.env_int_clamped("NY_TERRAIN_SHAPE",0,0,6) }
   if common.env_trim("NY_TERRAIN_SEED")!="" { _seed=common.env_int_clamped("NY_TERRAIN_SEED",0,0,99999) }
   ;; A machine with threads and graphics memory to spare sees farther.
   def int threads=info.cpu_logical_count(),discrete=int(gfx.renderer_frame_stats().get("device_type",0))==2 ? 1 : 0
   _side=2*common.env_int_clamped("NY_VOXEL_VIEW",discrete==1 && threads>=12 ? 10 : 5,3,16)
   _preload=common.env_int_clamped("NY_VOXEL_PRELOAD",0,0,1)==1 _preload_dirty=true
   _crew_n=threads/3
   if _crew_n<2 { _crew_n=2 }
   if _crew_n>14 { _crew_n=14 }
   _crew_n=common.env_int_clamped("NY_VOXEL_WORKERS",_crew_n,1,24)
   _cache_mb=common.env_int_clamped("NY_VOXEL_CACHE_MB",64,0,512)
   bricks.limit(_cache_mb*1048576)
   def int count=LEVELS*_side*_side
   _queue=zalloc(4*(count+512))
   _nodes=zalloc(40*count)
   _bounds=zalloc(8*count) _shown=zalloc(16*count) _stale=zalloc(count) _stale_n=0 _stale_from=0
   _visible=zalloc(4*(count+LEVELS))
   _crew=zalloc(_crew_n*JOB)
   _links=zalloc(128)
   _palette=_colors()
   _probe=trace.query()
   if !_nodes || !_queue || !_bounds || !_shown || !_visible || !_crew || !_links || !_palette || !_probe { return false }
   _origin=zalloc(16*LEVELS) _slabs=zalloc(16*count) _run=zalloc(32*count) _planes=zalloc(192)
   if !_origin || !_slabs || !_run || !_planes { return false }
   if !flora.open() { return false }
   _open_heights() _open_plants()
   _meshes=[] _waters=[] _threads=[] _stamp=[] _ghosts=[]
   for i in range(count) { store64(_nodes,1000000000,40*i) _meshes=_meshes.append(0) _waters=_waters.append(0) _stamp=_stamp.append(0) }
   for i in range(_crew_n) {
      def ptr job=_crew+JOB*i
      store64(job,atom.atomic_i64(),32)
      store64(job,malloc(2*TALL*LAYER),40)
      store64(job,malloc(8*6*LAYER),48)
      store64(job,malloc(8*TALL*NX),56)
      store64(job,malloc(QUADS*256),64)
      store64(job,malloc(QUADS*24),72)
      store64(job,malloc(16*100*(TALL/4+2)),104)
      store64(job,malloc(16*CH*CH),160)
      store64(job,malloc(4*TALL*LAYER),168) store64(job,malloc(SPOT*SPOTS),176)
      store64(job,malloc(16*TREES),192)
      _threads=_threads.append(0)
   }
   for i in range(2*LEVELS) { store64(_origin,1000000000,8*i) }
   _pending=0 _ready=0 _quads=0 _relink=true
   true
}

fn _slot(int level,int cx,int cz) int {
   def int a=((cx%_side)+_side)%_side,b=((cz%_side)+_side)%_side
   level*_side*_side+b*_side+a
}

fn _is(int level,int cx,int cz) bool {
   ;; This exact chunk is built (it may still be empty).
   def int at=40*_slot(level,cx,cz)
   load64(_nodes,at)==cx && load64(_nodes,at+8)==cz && load64(_nodes,at+16)==2
}

fn _drop(int slot,bool linger=false) {
   _coverage_dirty=true
   def int at=40*slot
   def f64 seen=load32_f32(_shown,16*slot)
   if load64(_nodes,at+16)==2 {
      _ready-=1 _quads-=load64(_nodes,at+32)
      if linger && seen>0.0 && (is_dict(_meshes[slot]) || is_dict(_waters[slot])) {
         ;; It leaves while it is on screen: let its place taker blend in over it.
         _ghosts=_ghosts.append([_meshes[slot],_waters[slot],slot/(_side*_side),load64(_nodes,at),load64(_nodes,at+8),seen,
               _grown && slot<SKY_LEVELS*_side*_side ? load32(_grown,16*slot) : 0,_grown && slot<SKY_LEVELS*_side*_side ? load32(_grown,16*slot+4) : 0,
               _grown && slot<SKY_LEVELS*_side*_side ? load32(_grown,16*slot+8) : 0])
         if _grown && slot<SKY_LEVELS*_side*_side { store32(_grown,0,16*slot) }
         _meshes[slot]=0 _waters[slot]=0
      }
      def built=_meshes[slot]
      if is_dict(built) { _retired=_retired.append([built,_frame]) _meshes[slot]=0 }
      def water=_waters[slot]
      if is_dict(water) { _retired=_retired.append([water,_frame]) _waters[slot]=0 }
      def ptr tree=load64(_nodes,at+24)
      if tree {
         for i in range(_linked) { if load64(_links,8*i)==tree { _unlink() break } }
         tri.destroy(tree)
      }
   }
   if _grown && slot<SKY_LEVELS*_side*_side { _give_row(load32(_grown,16*slot)) store64(_grown,0,16*slot) store64(_grown,0,16*slot+8) }
   store64(_nodes,0,at+16) store64(_nodes,0,at+24) store64(_nodes,0,at+32)
   store64(_slabs,0,16*slot) store64(_slabs,0,16*slot+8)
   if linger { store64(_shown,0,16*slot) store64(_shown,0,16*slot+8) }
}

fn _collect(int age) {
   ;; Buffers are freed at once, so wait until no queued frame can use them.
   mut int n=0
   while n<_retired.len && _frame-int(_retired[n][1])>=age { _=gfx.mesh_destroy(_retired[n][0]) n+=1 }
   if n>0 { _retired=slice(_retired,n,_retired.len) }
}

fn _recenter(f64 x,f64 z) {
   mut bool changed=false
   mut int level=0
   while level<LEVELS {
      def f64 span=float(CH)*FINE*float(1<<level)
      def int half=_side/2
      ;; Even origins keep each window on the next level's chunk edges. The
      ;; slack stops a player pacing over a border from rebuilding strips.
      def f64 mx=x/span-float(load64(_origin,16*level)+half),mz=z/span-float(load64(_origin,16*level+8)+half)
      if abs(mx)>1.25 || abs(mz)>1.25 {
         def int ox=2*_ifloor((x/span-float(half))*0.5+0.5)
         def int oz=2*_ifloor((z/span-float(half))*0.5+0.5)
         store64(_origin,ox,16*level) store64(_origin,oz,16*level+8)
         for j in range(_side) { for i in range(_side) {
               def int slot=_slot(level,ox+i,oz+j),at=40*slot
               if load64(_nodes,at)!=ox+i || load64(_nodes,at+8)!=oz+j {
                  _drop(slot,true)
                  store64(_nodes,ox+i,at) store64(_nodes,oz+j,at+8)
               }
            } }
         changed=true
      }
      level+=1
   }
   if changed { _prioritize(x,z) _preload_dirty=true }
}

fn _copy(ptr from,int bytes) ptr {
   def ptr out=malloc(bytes)
   if out { memcpy(out,from,bytes) }
   out
}

fn _mesh(ptr verts,int quads,ptr index,int saved=0) any {
   ;; Takes both arrays, whatever happens.
   if !verts || !index { free(verts) free(index) return 0 }
   def built=gfx.mesh_create_indexed(verts,quads*4-saved,index,quads*6,{"unlit":true,"no_cull":false,"vc_mode":1,"index_type_u32":true,"mesh_tasks":false,
         "lod":false,"clustered":false,"cluster_dag":false,"no_cpu_copy":true})
   if !is_dict(built) { free(verts) free(index) return 0 }
   ;; Indexed meshes start without the vertex colour mode.
   built["vc_mode"]=257
   if built.get("sbuf",0) {
      ;; Drawn from the GPU copy only; collision has its own triangles.
      free(verts) free(index)
      built["ptr"]=0 built["idx_ptr"]=0
   }
   built
}

fn _finish(int worker) {
   ;; Collect one chunk from its worker and hand it to the renderer.
   def ptr job=_crew+JOB*worker
   _=thread_join(_threads[worker])
   _threads[worker]=0
   def int level=load32(job,0),dry=load32(job,4),cx=load64(job,8),cz=load64(job,16),quads=load64(job,24)
   def ptr verts=load64(job,80),index=load64(job,88),tree=load64(job,96)
   def int slot=_slot(level,cx,cz),at=40*slot
   def ptr edits=load64(job,112)
   def int serial=edits ? load64(edits,8) : 0
   if edits { free(edits) store64(job,0,112) }
   if level==0 { bricks.put(_pack(cx,0,cz),load64(job,128)) store64(job,0,128) }
   def bool again=load64(_nodes,at+16)==2
   if load64(_nodes,at)!=cx || load64(_nodes,at+8)!=cz || (again && serial<=int(_stamp[slot])) {
      ;; It left the window while it was being built, or a newer one is in.
      if verts { free(verts) }
      if index { free(index) }
      if tree { tri.destroy(tree) }
      return
   }
   mut any built=0,water=0
   if quads>0 {
      ;; The water of a chunk is its own mesh: it is drawn over the finished
      ;; picture, so whatever stands in it can be seen through it.
      def int saved=load64(job,144)
      if dry<quads { water=_mesh(_copy(verts+256*dry-64*saved,(quads-dry)*256),quads-dry,_copy(index+24*dry,(quads-dry)*24)) }
      if dry>0 { built=_mesh(verts,dry,index,saved) }
      else { free(verts) free(index) }
   }
   if level<SKY_LEVELS && _heights>=0 {
      def int ax=((cx%_side)+_side)%_side,az=((cz%_side)+_side)%_side
      _=gfx.texture_update_part(_heights,CH*ax,CH*(_side*level+az),CH,CH,load64(job,160))
   }
   ;; An edited chunk swaps in whole, so there is never a hole in between.
   if again { _drop(slot) }
   if level<SKY_LEVELS { _keep_trees(job,slot) }
   memcpy(_bounds+slot*8,job+120,8)
   _stamp[slot]=serial
   _meshes[slot]=built _waters[slot]=water
   store64(_slabs,gfx.mesh_slab(built),16*slot) store64(_slabs,gfx.mesh_slab(water),16*slot+8)
   store64(_nodes,2,at+16) store64(_nodes,tree,at+24) store64(_nodes,quads,at+32)
   _coverage_dirty=true
   _ready+=1 _quads+=quads
   if level==0 && abs(cx-_link_x)<=1 && abs(cz-_link_z)<=1 { _relink=true }
}

fn _index_edit(int x,int z,int index) {
   ;; Membership is permanent even when a block is dug out again. A worker
   ;; sees the last value of each cell, in the same order as the edit log.
   for level in range(EDIT_LEVELS) {
      def int u=x>>level,v=z>>level
      def int r=level==0 ? 7 : 1
      mut int b=(v-r)>>5
      while b<=((v+r)>>5) {
         mut int a=(u-r)>>5
         while a<=((u+r)>>5) {
            def int key=_pack(a,level,b)
            def list entries=_by_chunk.get(key,[])
            _by_chunk[key]=entries.append(index)
            a+=1
         }
         b+=1
      }
   }
}

fn _gather(int level,int cx,int cz) ptr {
   ;; Only copy local edits. No worker holds a pointer into the growing log.
   if _edit_count==0 || level>=EDIT_LEVELS { return 0 }
   def list entries=_by_chunk.get(_pack(cx,level,cz),[])
   def int n=entries.len
   if n==0 { return 0 }
   def ptr out=malloc(16+40*n)
   if !out { return 0 }
   store64(out,n,0) store64(out,_serial,8)
   for i in range(n) { memcpy(out+16+40*i,_edits+40*int(entries[i]),40) }
   out
}

fn _give(int worker,int slot) {
   def ptr job=_crew+JOB*worker
   def int at=40*slot
   store64(job,slot/(_side*_side),0)
   store64(job,load64(_nodes,at),8) store64(job,load64(_nodes,at+8),16)
   if slot<_side*_side && _cache_mb>0 {
      store64(job,bricks.take(_pack(load64(job,8),0,load64(job,16))),128)
   }
   store64(job,_cache_mb,136)
   store64(job,_gather(slot/(_side*_side),load64(_nodes,at),load64(_nodes,at+8)),112)
   if load64(_nodes,at+16)!=2 { store64(_nodes,1,at+16) }
   atom.atomic_store(load64(job,32),0)
   _threads[worker]=thread_spawn(_work,job)
}

fn _prioritize(f64 x,f64 z) {
   ;; Stable buckets of siblings. Rebuild only when a window moves.
   ;; Near siblings precede the horizon in the same distance band.
   def int count=LEVELS*_side*_side
   def ptr heads=_queue+4*count
   memset(heads,0,512*4)
   for slot in range(count) {
      def int at=40*slot
      if load64(_nodes,at+16)!=0 { continue }
      def int level=slot/(_side*_side)
      def f64 span=float(CH)*FINE*float(1<<level)
      def int gx=load64(_nodes,at)>>1,gz=load64(_nodes,at+8)>>1
      def f64 dx=abs(float(gx*2+1)-x/span),dz=abs(float(gz*2+1)-z/span)
      def int bucket=int((dx>dz ? dx : dz)*32.0)+level
      ;; Empty slots have no quads. Borrow their count as a link.
      store64(_nodes,load32(heads,4*bucket),at+32)
      store32(heads,slot+1,4*bucket)
   }
   _pending=0
   for i in range(512) {
      mut int link=load32(heads,4*(511-i))
      while link>0 {
         def int slot=link-1
         link=load64(_nodes,40*slot+32)
         store64(_nodes,0,40*slot+32)
         store32(_queue,slot,4*_pending) _pending+=1
      }
   }
}

mut int _finest=0 ; finest level worth building from this height
mut int _skip=0 ; first slot of that level
mut f64 _was_x=0.0,_was_z=0.0,_go_x=0.0,_go_z=0.0
mut int _was_at=0

fn _within(f64 v,f64 most) f64 { v>most ? most : (v< -most ? -most : v) }

fn _travel(f64 x,f64 z) {
   ;; How fast the player crosses the land, eased; a jump across it is none.
   def int now=ticks()
   def f64 dt=float(now-_was_at)*1e-9,dx=x-_was_x,dz=z-_was_z
   if _was_at==0 || dt>0.5 || dx*dx+dz*dz>1440000.0*dt*dt+1.0 { _go_x=0.0 _go_z=0.0 }
   elif dt>0.0005 {
      def f64 take=dt>0.1 ? 0.5 : dt*5.0
      _go_x+=(dx/dt-_go_x)*take _go_z+=(dz/dt-_go_z)*take
   } else { return }
   _was_x=x _was_z=z _was_at=now
}

fn _clearance(f64 x,f64 z) f64 {
   ;; Open air between the eye and the highest ground on the next second and
   ;; a half of the way. Zero when the eye is somewhere else.
   if abs(_eye_x-x)>40.0 || abs(_eye_z-z)>40.0 { return 0.0 }
   mut f64 top=height(x,z)
   if abs(_go_x)+abs(_go_z)>8.0 {
      for i in range(6) {
         def f64 t=float(i+1)*0.25,h=height(x+_go_x*t,z+_go_z*t)
         if h>top { top=h }
      }
   }
   _eye_y-top
}

fn _climb(f64 x,f64 z,f64 above) {
   ;; High over the land its small blocks are finer than a pixel, and fast
   ;; over it they are gone before they are built. Leaving them out keeps the
   ;; view cheap and complete.
   mut int want=0
   mut f64 bound=480.0/(1.0+sqrt(_go_x*_go_x+_go_z*_go_z)/75.0)
   while want<5 && above>bound*(want>=_finest ? 1.12 : 1.0) { want+=1 bound*=2.0 }
   if want!=_finest { _coverage_dirty=true _finest=want _skip=want*_side*_side _prioritize(x,z) }
}

fn _next() int {
   def int from=_skip
   while _pending>0 {
      _pending-=1
      def int slot=load32(_queue,4*_pending)
      if slot<from { continue }
      if load64(_nodes,40*slot+16)==0 { return slot }
   }
   -1
}

mut int _first=0 ; worker looked at first, so none waits its turn for long

fn _pump(int uploads) {
   ;; Take in what is finished until a few milliseconds of the frame are used.
   def int began=ticks()
   mut int done=0,n=0
   _first=(_first+1)%_crew_n
   while n<_crew_n {
      def int i=(n+_first)%_crew_n
      if _threads[i] && done<uploads && (done==0 || ticks()-began<2500000) && atom.atomic_load(load64(_crew+JOB*i,32))!=0 { _finish(i) done+=1 }
      if !_threads[i] && _stale_n>0 {
         def int slot=_next_stale()
         if slot>=0 && load64(_nodes,40*slot+16)!=0 { _give(i,slot) }
      }
      if !_threads[i] && _pending>0 {
         def int slot=_next()
         if slot<0 { _pending=0 } else { _give(i,slot) }
      }
      n+=1
   }
}

fn _wait_near(int cx,int cz) {
   ;; Never let the player reach ground that has no collision yet: on entry,
   ;; after a jump across the map, or if the workers fall behind.
   mut bool missing=true
   while missing {
      missing=false
      for j in range(3) { for i in range(3) {
            def int nx=cx+i-1,nz=cz+j-1,slot=_slot(0,nx,nz),at=40*slot
            if _is(0,nx,nz) { continue }
            missing=true
            if load64(_nodes,at+16)==0 {
               for w in range(_crew_n) { if !_threads[w] && load64(_nodes,at+16)==0 { _give(w,slot) } }
            }
         } }
      if !missing { break }
      ;; Join only what is needed or done: a worker may be at a far larger
      ;; piece of the horizon.
      mut int joined=0
      for w in range(_crew_n) {
         if !_threads[w] { continue }
         def ptr job=_crew+JOB*w
         def bool here=load32(job,0)==0 && abs(load64(job,8)-cx)<=1 && abs(load64(job,16)-cz)<=1
         if here || atom.atomic_load(load64(job,32))!=0 { _finish(w) joined+=1 }
      }
      if joined==0 { msleep(1) }
   }
}

fn _unlink() {
   ;; Take our trees out of the borrowed collision chain.
   mut int k=0
   while k<_linked {
      def ptr part=load64(_links,8*k)
      mut ptr at=_root
      mut int n=0
      while at && n<64 {
         def ptr next=tri.attachment(at)
         if next==part { _=tri.attach(at,tri.attachment(part)) break }
         at=next n+=1
      }
      _=tri.attach(part,0)
      k+=1
   }
   _linked=0 _relink=true
}

fn _link(int cx,int cz) {
   _unlink()
   for j in range(3) { for i in range(3) {
         def ptr part=load64(_nodes,40*_slot(0,cx+i-1,cz+j-1)+24)
         if !part { continue }
         mut ptr at=_root
         mut int n=0
         while tri.attachment(at) && n<64 { at=tri.attachment(at) n+=1 }
         if tri.attach(at,part) { store64(_links,part,8*_linked) _linked+=1 }
      } }
   _relink=false _link_x=cx _link_z=cz
}

fn freeze(bool on) { _freeze=on }

fn frozen() bool { _freeze }

fn cache_stats() list { bricks.stats() }

fn step(ptr tree,f64 x,f64 z,f64 vertical_speed=0.0) {
   "Stream around the player and keep collision under them. Call once a frame."
   if !tree || !_open() { return }
   if tree!=_root {
      ;; A new physics world: its old chain went with it.
      mut int k=0
      while k<_linked { def ptr part=load64(_links,8*k) _=tri.attach(part,0) k+=1 }
      _linked=0 _root=tree _relink=true
   }
   _frame+=1
   if _wanted.len>0 && ticks()-_wanted_at>350000000 { _=_apply_world() }
   _collect(6)
   if _freeze && _linked>0 && !_relink { return }
   _travel(x,z)
   def f64 above=_clearance(x,z)
   ;; Build toward where the player is going.
   ;; The lead stays short enough that the finest window, with its slack,
   ;; still holds the ground at the player's feet.
   def int spare=_side/2-4
   def f64 most=spare>0 ? float(spare)*float(CH)*FINE : 0.0
   _recenter(x+_within(_go_x*0.35,most),z+_within(_go_z*0.35,most))
   def f64 span=float(CH)*FINE
   def int cx=_ifloor(x/span),cz=_ifloor(z/span)
   ;; Flight integrates up to 100 ms. A dive can cover the normal
   ;; 60 m collision margin in one step, even with no horizontal motion.
   def f64 approach=above+min(0.0,vertical_speed)*0.1
   _climb(x,z,approach<60.0 ? 0.0 : above)
   ;; Opt-in picture/capture preload: finish the whole streaming window before
   ;; drawing so distant terrain never appears as coarse fallback chunks.
   if _preload && _preload_dirty {
      settle(x,z)
      _preload_dirty=false
   }
   ;; Well clear of the land there is nothing to land on yet.
   if _finest==0 && approach<60.0 { _wait_near(cx,cz) }
   ;; Many cores finish chunks faster than a frame should take them in.
   _pump(_pending>0 ? 6 : 2)
   if _relink || cx!=_link_x || cz!=_link_z { _link(cx,cz) }
}

fn lost(f64 x,f64 y,f64 z) bool {
   "True below everything that is ever dug: a body here slipped into the rock."
   y<height(x,z)-HALL-14.0
}

fn settle(f64 x,f64 z) {
   "Build everything around a point now, for tests and pictures."
   if !_open() { return }
   _recenter(x,z)
   mut int busy=1
   while busy>0 || _pending>0 || _stale_n>0 {
      _pump(0)
      busy=0
      for w in range(_crew_n) { if _threads[w] { _finish(w) busy+=1 } }
   }
}

fn stats() list {
   "Built chunks, chunks in all windows, and triangles."
   [_ready,_nodes ? LEVELS*_side*_side : 0,2*_quads]
}

fn release() {
   "Stop the workers and free every chunk. The renderer must be idle."
   if !_nodes { return }
   _unlink()
   for w in range(_crew_n) { if _threads[w] { _finish(w) } }
   for slot in range(LEVELS*_side*_side) { _drop(slot) }
   for g in _ghosts { for k in range(2) { if is_dict(g[k]) { _retired=_retired.append([g[k],_frame]) } } }
   _ghosts=[]
   _collect(0)
   bricks.clear() flora.close() _freeze=false
   if _scratch { free(_scratch) _scratch=0 _last_key= -1 }
   for i in range(_crew_n) {
      def ptr job=_crew+JOB*i
      atom.atomic_free(load64(job,32))
      for at in [40,48,56,64,72,104,160,168,176,192] { free(load64(job,int(at))) }
   }
   if is_dict(_sheet) { _=gfx.mesh_destroy(_sheet) _sheet=0 }
   free(_queue) _queue=0
   free(_stale) _stale=0 _stale_n=0 _stale_from=0
   free(_nodes) free(_bounds) free(_shown) free(_visible) free(_crew) free(_links) free(_palette) free(_probe)
   _painted= -1 _faded=0 _coverage_dirty=true _coverage_frame=0
   _probe=0 _stamp=[] _aimed={} _preview_key=[]
   _nodes=0 _bounds=0 _shown=0 _visible=0 _crew=0 _links=0 _palette=0 _root=0
   if _heights>=0 { gfx.texture_destroy(_heights) _heights= -1 }
   if _plants>=0 { gfx.texture_destroy(_plants) _plants= -1 }
   free(_grown) _grown=0 _rows=[] _rows_left=[]
   free(_origin) free(_slabs) free(_run) free(_planes) _origin=0 _slabs=0 _run=0 _planes=0
   _meshes=[] _waters=[] _threads=[] _linked=0
   _pending=0 _ready=0 _quads=0 _finest=0 _skip=0
}

;; ---- Digging and building -------------------------------------------------
fn live(ptr owner=0) bool {
   "A portal preview can own a terrain tree while the player is still in the Lab."
   _nodes!=0 && _root!=0 && (!owner || owner==_root)
}

fn materials() list {
   "Blocks a player can place: id, name and colour."
   if _kinds.len>0 { return _kinds }
   def list ids=[GRASS,DIRT,ROCK,SLATE,SAND,RED,BARK,OAK,SNOW,GLOW,DRY,LUSH,PINE,AMBER,MAPLE,BAND,10,11,12,BASALT,PALE,16]
   def list names=["Grass","Dirt","Stone","Slate","Sand","Red sand","Wood","Leaves","Snow","Crystal","Prairie","Moss","Pine","Amber","Maple","Ochre","Rust","Clay","Chalk","Basalt","Limestone","Spruce"]
   def ptr p=_colors()
   mut list out=[]
   for i in range(ids.len) {
      def int c=load32(p,4*int(ids[i]))
      out=out.append({"id":int(ids[i]),"name":names[i],"color":[float(c&255)/255.0,float((c>>8)&255)/255.0,float((c>>16)&255)/255.0,1.0]})
   }
   free(p)
   _kinds=out
   out
}

fn _pack(int x,int y,int z) int { ((x+0x100000)<<36)|((z+0x100000)<<14)|(y+0x1000) }

fn _above(int x,int y,int z) bool {
   ;; Which of a chunk's two passes owns a cell: the land or the islands.
   def f64 px=(float(x)+0.5)*FINE,pz=(float(z)+0.5)*FINE,py=SEA+(float(y)+0.5)*FINE,h=height(px,pz)
   if py>h+90.0 { return true }
   def f64 e=_isle(px,pz)
   if e<=0.0 { return false }
   def f64 b=_isle_bottom(px,pz,e,_isle_top(px,pz,e))
   py>h && py>0.5*(h+b)
}

fn aim(list eye,list forward,f64 reach=6.0) dict {
   "The block looked at and the free cell on its face, in the shape the build tool shows."
   _aimed={}
   def dict out={"world":true,"name":"","can_break":false,"can_place":false,"can_reset":false,"hint":"Nothing in reach"}
   if !live() || eye.len!=3 || forward.len!=3 { return out }
   def f64 x=float(eye[0]),y=float(eye[1]),z=float(eye[2])
   def f64 fx=float(forward[0]),fy=float(forward[1]),fz=float(forward[2])
   if abs(x)>500000.0 || abs(z)>500000.0 { return out }
   if !trace.ray(_probe,_root,x,y,z,fx*reach,fy*reach,fz*reach) { return out }
   def f64 t=trace.fraction(_probe)*reach
   def f64 nx=trace.normal(_probe,0),ny=trace.normal(_probe,1),nz=trace.normal(_probe,2)
   def f64 px=x+fx*t,py=y+fy*t-SEA,pz=z+fz*t
   ;; A quarter block to either side of the face, so edges cannot flicker.
   def f64 k=0.25*FINE
   def int cx=_ifloor((px-nx*k)/FINE)
   def int cy=_ifloor((py-ny*k)/FINE)
   def int cz=_ifloor((pz-nz*k)/FINE)
   def list cell=[cx,cy,cz]
   def list next=[_ifloor((px+nx*k)/FINE),_ifloor((py+ny*k)/FINE),_ifloor((pz+nz*k)/FINE)]
   def bool block=trace.owner(_probe)==MARK
   ;; Use exactly the rounded top of this column from _pass. The lowest
   ;; removable cell must still have a solid neighbour below it.
   def f64 ground=height((float(cx)+0.5)*FINE,(float(cz)+0.5)*FINE)
   def int surface=_ifloor((ground-SEA)/FINE+0.5)
   def bool deep=cy<surface-DIG_CELLS
   out["can_break"]=block && !deep out["can_place"]=block || abs(ny)>0.999 || abs(nx)>0.999 || abs(nz)>0.999
   out["hint"]=deep ? "Bedrock" : (block ? "Break this block or place on its face" : "Too solid to break")
   out["cell"]=cell out["next"]=next out["point"]=[x+fx*t,y+fy*t,z+fz*t] out["normal"]=[nx,ny,nz]
   _aimed=out
   out
}

fn _touch(int x,int z,bool far,bool glow) {
   ;; Queue every built chunk whose cells or margin hold this column.
   for level in range(far ? EDIT_LEVELS : 1) {
      def int cx=x>>level,cz=z>>level
      for j in range(2) { for i in range(2) {
            def int r=level==0 && glow ? 7 : 1
            def int a=(cx-r+2*r*i)>>5,b=(cz-r+2*r*j)>>5
            def int slot=_slot(level,a,b),at=40*slot
            if load64(_nodes,at)!=a || load64(_nodes,at+8)!=b || load64(_nodes,at+16)==0 { continue }
            _mark_stale(slot)
         } }
   }
}

fn edit(bool place,int kind,dict body) bool {
   brush("Block",place,kind,body)
}

fn _room(int x,int y,int z,dict body) bool {
   ;; Never inside the player.
   def f64 bx=float(body["x"]),by=float(body["y"]),bz=float(body["z"]),low=SEA+float(y)*FINE
   if y>1000 { return false }
   ;; Distance from the upright capsule segment to the cell, including
   ;; both round ends. The body origin is the centre of the lower cap.
   def f64 dx=abs(bx-(float(x)+0.5)*FINE)-0.5*FINE
   def f64 dz=abs(bz-(float(z)+0.5)*FINE)-0.5*FINE
   def f64 tall=float(body.get("height",1.42))
   def f64 dy=by>low+FINE ? by-low-FINE : (low>by+tall ? low-by-tall : 0.0)
   if (dx>0.0 ? dx*dx : 0.0)+(dz>0.0 ? dz*dz : 0.0)+dy*dy<0.185*0.185 {
      return false
   }
   true
}

fn _write(int x,int y,int z,int wanted,list anchor,bool replace) bool {
   def bool place=wanted!=0
   def int key=_pack(x,y,z),before=_recording ? voxel(x,y,z) : 0
   mut int i=int(_edit_at.get(key,-1))
   mut bool glow=wanted==GLOW || wanted==LAVA
   mut bool built=place
   if i>=0 {
      def int was=load64(_edits,40*i+24)
      if was==wanted || (!replace && place && was!=0) { return false }
      if was!=0 { built=true }
      if was==GLOW || was==LAVA { glow=true }
   } else {
      if _edit_count>=_edit_room {
         def int room=_edit_room==0 ? 256 : 2*_edit_room
         def ptr grown=malloc(40*room)
         if !grown { return false }
         if _edits { memcpy(grown,_edits,40*_edit_count) free(_edits) }
         _edits=grown _edit_room=room
      }
      i=_edit_count
      _edit_count+=1
      _edit_at[key]=i
      _index_edit(x,z,i)
      ;; A block stays in the pass of the one it leans on.
      def list base=anchor.len==3 ? anchor : [x,y,z]
      def int from=int(_edit_at.get(_pack(int(base[0]),int(base[1]),int(base[2])),-1))
      def bool sky=place && from>=0 && from!=i ? load64(_edits,40*from+32)==1 : _above(x,y,z)
      store64(_edits,x,40*i) store64(_edits,y,40*i+8) store64(_edits,z,40*i+16)
      store64(_edits,sky ? 1 : 0,40*i+32)
   }
   if _recording {
      ;; What stood there, for undo: an earlier edit or the land itself.
      _stroke=_stroke.append([x,y,z,before,wanted])
   }
   store64(_edits,wanted,40*i+24)
   _serial+=1
   _touch(x,z,built,glow)
   true
}

;; One read-only scratch chunk for brush queries while a page is on loan,
;; outside the LRU, or above the ground pass. No mesh or BVH is generated.
fn _sample_chunk(int x,int y,int z,bool sky) int {
   def int key=_pack(x>>5,sky ? 1 : 0,z>>5)
   if !_scratch {
      _scratch=zalloc(JOB+TALL*LAYER+48*LAYER+16*100*(TALL/4+2))
      if !_scratch { return -1 }
      store64(_scratch,_scratch+JOB,40)
      store64(_scratch,_scratch+JOB+TALL*LAYER,48)
      store64(_scratch,_scratch+JOB+(TALL+48)*LAYER,104)
   }
   if key!=_last_key {
      store64(_scratch,x>>5,8) store64(_scratch,z>>5,16)
      _layers=_field(_scratch,sky)
      _last_key=key
   }
   def int k=y-load64(_scratch,152)
   if k<0 || k>=_layers { return 0 }
   load8(load64(_scratch,40),k*LAYER+((z&31)+1)*NX+(x&31)+1)
}

fn voxel(int x,int y,int z) int {
   "Read the edit overlay first, then the resident static page. -1 is unknown."
   def int i=int(_edit_at.get(_pack(x,y,z),-1))
   if i>=0 { return load64(_edits,40*i+24) }
   def ptr page=bricks.peek(_pack(x>>5,0,z>>5))
   if !live() { return -1 }
   ;; Ground pages near the plaza never overlap floating islands.
   def bool sky=(x< -250 || x>=250 || z< -250 || z>=250) && _above(x,y,z)
   if sky || !page { return _sample_chunk(x,y,z,sky) }
   bricks.material(page,x&31,y,z&31)
}

fn _diggable(int x,int y,int z) bool {
   y>=_ifloor((height((float(x)+0.5)*FINE,(float(z)+0.5)*FINE)-SEA)/FINE+0.5)-DIG_CELLS
}

fn strike(ptr tree,int owner,list point,list normal) bool {
   "A resolved projectile contact. Never change the build tool's aim."
   if owner!=MARK || !tree || !live(tree) || point.len!=3 || normal.len!=3 { return false }
   def int x=_ifloor(float(point[0])/FINE-float(normal[0])*0.25)
   def int y=_ifloor((float(point[1])-SEA)/FINE-float(normal[1])*0.25)
   def int z=_ifloor(float(point[2])/FINE-float(normal[2])*0.25)
   if !_diggable(x,y,z) { return false }
   _write(x,y,z,0,[],false)
}

mut list _fires=[]

fn _ignite(int x,int y,int z) bool {
   if _fires.len>=64 { return false }
   def int k=voxel(x,y,z)
   if k<BARK || k>MAPLE || !_write(x,y,z,LAVA,[],true) { return false }
   _fires=_fires.append([x,y,z,0.0])
   true
}

fn fire_step(f64 dt) list {
   "Step a bounded active frontier. Return the positions that emit sparks."
   if _fires.len==0 || dt<=0.0 { return [] }
   def list batch=_fires
   _fires=[]
   mut list visible=[]
   for f in batch {
      def int x=int(f[0]),y=int(f[1]),z=int(f[2])
      def f64 age=float(f[3]),now=age+dt
      if voxel(x,y,z)!=LAVA { continue }
      if now>=1.8 {
         _=_write(x,y,z,0,[],true)
         continue
      }
      f[3]=now _fires=_fires.append(f)
      visible=visible.append([(float(x)+0.5)*FINE,SEA+float(y+1)*FINE,(float(z)+0.5)*FINE])
   }
   for f in batch {
      def f64 now=float(f[3])
      if now<0.92 || now-dt>=0.92 { continue }
      def int x=int(f[0]),y=int(f[1]),z=int(f[2])
      if voxel(x,y,z)!=LAVA { continue }
      for d in [[0,1,0],[1,0,0],[-1,0,0],[0,0,1],[0,0,-1],[0,-1,0]] {
         _=_ignite(x+int(d[0]),y+int(d[1]),z+int(d[2]))
      }
   }
   visible
}

mut list _blueprint=[]

fn _template_cells(bool place,dict body,int radius) list {
   ;; Copy only authored blocks. Offset the bottom of the copy onto the
   ;; aimed face so a pick on the roof can still be placed on flat ground.
   mut list cells=[]
   if !place {
      def p=_aimed["cell"]
      def int r=max(1,min(3,radius))
      for x in range(int(p[0])-r,int(p[0])+r+1) {
         for z in range(int(p[2])-r,int(p[2])+r+1) {
            for y in range(int(p[1])-r,int(p[1])+r+1) {
               def int i=int(_edit_at.get(_pack(x,y,z),-1))
               if i>=0 && load64(_edits,40*i+24)>0 { cells=cells.append([x,y,z]) }
            }
         }
      }
   } else {
      def p=_aimed["next"]
      for row in _blueprint {
         def int x=int(p[0])+int(row[0]),y=int(p[1])+int(row[1]),z=int(p[2])+int(row[2])
         if voxel(x,y,z)!=0 || !_room(x,y,z,body) { return [] }
         cells=cells.append([x,y,z])
      }
   }
   cells
}

fn selection(str tool,bool place,int kind,dict body,int radius=2) list {
   "Resolve the exact writable cells without touching the edit log or the aim."
   def bool surface=place && (tool=="Paint" || tool=="Ignite")
   if !live() || !_aimed.get(place && !surface ? "can_place" : "can_break",false) { return [] }
   if place && (kind<=0 || (kind>GLOW && kind!=BASALT) || kind==WATER || kind==WATER+1) { return [] }
   if tool=="Blueprint" { return _template_cells(place,body,radius) }
   def list targets=stamps.cells(tool,place,_aimed["cell"],_aimed["next"],radius)
   mut list out=[]
   for p in targets {
      def int x=p[0],y=p[1],z=p[2]
      def int old=voxel(x,y,z)
      if place && !surface {
         if old!=0 || !_room(x,y,z,body) {
            if tool=="Beam" || tool=="Pillar" { break }
            continue
         }
      } else {
         if old<=0 || old==WATER || old==FALLS || !_diggable(x,y,z) { continue }
         if surface && (tool=="Paint" ? old==kind : (old<BARK || old>MAPLE || _fires.len>=64)) { continue }
      }
      out=out.append(p)
   }
   out
}

mut bool _recording=false
mut list _stroke=[]
mut list _strokes=[]
mut list _undone=[]
mut bool _mirrored=false

fn block_mirror(int on= -1) bool {
   "Mirror every stroke over the plane x = 0, for models."
   if on>=0 { _mirrored=on>0 }
   _mirrored
}

fn _stroke_again(bool back) bool {
   ;; Move the newest stroke of one pile to the other and play it.
   def list pile=back ? _strokes : _undone
   def int n=pile.len
   if n==0 { return false }
   def list last=pile[n-1]
   def list rest=slice(pile,0,n-1)
   for i in range(last.len) {
      def int at=back ? last.len-1-i : i
      def list c=last[at]
      def int kind=back ? int(c[3]) : int(c[4])
      _=_write(int(c[0]),int(c[1]),int(c[2]),kind,[],true)
   }
   if back { _strokes=rest _undone=_undone.append(last) }
   else { _undone=rest _strokes=_strokes.append(last) }
   true
}

fn block_undo() bool {
   "Take back the last stroke."
   return _stroke_again(true)
}

fn block_redo() bool {
   "Do a stroke again that was taken back."
   return _stroke_again(false)
}

fn block_built() int {
   "Blocks placed in this world."
   mut int n=0
   for i in range(_edit_count) { if load64(_edits,40*i+24)!=0 { n+=1 } }
   n
}

fn block_file(str base) str {
   "One slot for each shape, seed and relief, matching the in-memory shelves."
   if base=="" { return "" }
   base+".quarry-"+to_str(_shape_id)+"-"+to_str(_seed)+"-"+to_str(_relief)+".json"
}

fn block_save(str file) bool {
   "Save the active world’s edit overlay, including holes and floating builds."
   if file=="" || _wanted.len!=0 || _edit_count>65536 { return false }
   mut list rows=[]
   for i in range(_edit_count) {
      def int k=40*i
      rows=rows.append([load64(_edits,k),load64(_edits,k+8),load64(_edits,k+16),load64(_edits,k+24),load64(_edits,k+32)])
   }
   sessionfile.write_text(file,json_encode(["ny-quarry-1",_world_key(),rows]))
}

fn _restore_blocks(list rows) bool {
   if rows.len>65536 { return false }
   mut dict index={}
   for i in range(rows.len) {
      def row=rows[i]
      if !is_list(row) || row.len!=5 { return false }
      for value in row { if !is_int(value) { return false } }
      def int x=int(row[0]),y=int(row[1]),z=int(row[2]),kind=int(row[3]),sky=int(row[4])
      if x< -1048576 || x>=1048576 || z< -1048576 || z>=1048576 || y< -4096 || y>1000 { return false }
      if kind<0 || kind>PALE || sky<0 || sky>1 { return false }
      def int key=_pack(x,y,z)
      if index.contains(key) { return false }
      index[key]=i
   }
   def int room=max(256,rows.len)
   def ptr next=malloc(40*room)
   if !next { return false }
   for i in range(rows.len) {
      for j in range(5) { store64(next,int(rows[i][j]),40*i+8*j) }
   }
   ;; Finish readers before swapping. Discard old undo and cached collision
   ;; pages, then let the normal streaming queue rebuild the visible slots.
   for w in range(_crew_n) { if _threads[w] { _finish(w) } }
   forget()
   _edits=next _edit_count=rows.len _edit_room=room _edit_at=index
   for i in range(rows.len) { _index_edit(int(rows[i][0]),int(rows[i][2]),i) }
   bricks.clear() _last_key= -1 _serial+=1 _aimed={} _lifted=_frame+90
   for slot in range(LEVELS*_side*_side) {
      if load64(_nodes,40*slot+16)==2 { _stamp[slot]= -1 _mark_stale(slot) }
   }
   true
}

fn block_load(str file) bool {
   "Reject a different world or a malformed overlay before changing local edits."
   if !live() || file=="" || _wanted.len!=0 { return false }
   match file_read(file) {
      ok(data) -> {
         if data.len>3145728 { return false }
         def doc=json_decode(data)
         if !is_list(doc) || doc.len!=3 || doc[0]!="ny-quarry-1" || doc[1]!=_world_key() || !is_list(doc[2]) { return false }
         return _restore_blocks(doc[2])
      }
      err(_) -> { return false }
   }
}

fn block_export(str file) bool {
   "Write everything built here as one GLB model: outside faces only, one material a block kind, standing on its lowest block. Never overwrites a file."
   def dict full={}
   mut list cells=[]
   mut int lx=1<<40,ly=1<<40,lz=1<<40,hx= -(1<<40),hz= -(1<<40)
   for i in range(_edit_count) {
      def int k=load64(_edits,40*i+24)
      if k==0 || k==WATER || k==WATER+1 { continue }
      def int x=load64(_edits,40*i),y=load64(_edits,40*i+8),z=load64(_edits,40*i+16)
      full[_pack(x,y,z)]=true cells=cells.append([x,y,z,k])
      if x<lx { lx=x } if y<ly { ly=y } if z<lz { lz=z } if x>hx { hx=x } if z>hz { hz=z }
   }
   if cells.len==0 || osfs.is_file(file) { return false }
   def f64 mx=0.5*float(lx+hx+1),mz=0.5*float(lz+hz+1)
   def dict parts={}
   for c in cells {
      def int k=int(c[3])
      if !parts.contains(k) { parts[k]={"positions":[],"normals":[],"indices":[]} }
      def dict part=parts[k]
      for f in range(6) {
         def int axis=f/2,side=f&1
         def n=[0,0,0]
         n[axis]=side==1 ? 1 : -1
         if full.contains(_pack(int(c[0])+int(n[0]),int(c[1])+int(n[1]),int(c[2])+int(n[2]))) { continue }
         def int u=(axis+1)%3,v=(axis+2)%3,first=part["positions"].len/3
         for q in range(4) {
            def p=[int(c[0]),int(c[1]),int(c[2])]
            p[axis]=int(p[axis])+side
            p[u]=int(p[u])+(q==1 || q==2 ? 1 : 0) p[v]=int(p[v])+(q>1 ? 1 : 0)
            part["positions"]=part["positions"].append((float(p[0])-mx)*FINE).append(float(int(p[1])-ly)*FINE).append((float(p[2])-mz)*FINE)
            part["normals"]=part["normals"].append(float(n[0])).append(float(n[1])).append(float(n[2]))
         }
         for o in(side==1 ? [0,1,2,0,2,3] : [0,2,1,0,3,2]) { part["indices"]=part["indices"].append(first+int(o)) }
      }
   }
   def dict ctx=builder.document("Nytrix voxel model"),doc=builder.json_doc(ctx)
   mut list prims=[]
   for k in parts.keys() {
      def dict prim=builder.primitive(ctx,parts[k])
      if prim.len==0 { return false }
      mut list tint=[0.8,0.8,0.8,1.0]
      for m_ in materials() { if int(m_["id"])==int(k) { tint=m_["color"] } }
      prim["material"]=builder.push(doc,"materials",{"name":"block "+to_str(k),"pbrMetallicRoughness":{"baseColorFactor":tint,"metallicFactor":0.0,"roughnessFactor":0.9}})
      prims=prims.append(prim)
   }
   def int mesh=builder.push(doc,"meshes",{"name":"model","primitives":prims}),node=builder.push(doc,"nodes",{"name":"model","mesh":mesh})
   doc["scenes"]=[{"nodes":[node]}] doc["scene"]=0
   builder.write_glb(ctx,file)
}

fn brush(str tool,bool place,int kind,dict body,int radius=2) bool {
   "Primary removes the shape. Secondary builds, paints or ignites."
   def list targets=selection(tool,place,kind,body,radius)
   if tool=="Blueprint" && !place {
      if targets.len==0 { return false }
      def origin=_aimed["cell"]
      mut int base=int(targets[0][1])
      for p in targets { base=min(base,int(p[1])) }
      mut list rows=[]
      for p in targets {
         rows=rows.append([int(p[0])-int(origin[0]),int(p[1])-base,int(p[2])-int(origin[2]),voxel(p[0],p[1],p[2])])
      }
      _blueprint=own(rows) _preview_key=[]
      return true
   }
   mut bool changed=false
   _recording=true _stroke=[]
   for j in range(targets.len) {
      def p=targets[j]
      if place && tool=="Ignite" { _recording=false return _ignite(p[0],p[1],p[2]) }
      mut int wanted=place ? kind : 0
      if tool=="Blueprint" { wanted=int(_blueprint[j][3]) }
      elif place && tool=="Pillar" && j==radius*2 { wanted=GLOW }
      def bool paint=place && tool=="Paint"
      if _write(p[0],p[1],p[2],wanted,place && !paint ? _aimed["cell"] : [],paint) { changed=true }
      if _mirrored && tool!="Blueprint" && _write(-1-int(p[0]),p[1],p[2],wanted,[],paint) { changed=true }
   }
   _recording=false
   if _stroke.len>0 {
      _strokes=_strokes.append(_stroke) _undone=[] _stroke=[]
      if _strokes.len>256 { _strokes=slice(_strokes,1,_strokes.len) }
   }
   changed
}

fn forget() {
   "Drop every edit. Chunks already built keep theirs until they are rebuilt."
   _fires=[]
   if _edits { free(_edits) }
   _edits=0 _edit_count=0 _edit_room=0 _edit_at={} _by_chunk={} _preview_key=[] _strokes=[] _undone=[]
}

mut list _preview_key=[],_cut_edges=[],_add_edges=[]
mut int _cut_count=0,_add_count=0

fn _segments(list edges) list {
   mut list lines=[]
   for edge in edges {
      def q=edge[0]
      def int axis=edge[1]
      def p=[float(q[0])*FINE,SEA+float(q[1])*FINE,float(q[2])*FINE]
      def end=[p[0],p[1],p[2]]
      end[axis]+=FINE*float(edge[2])
      lines=lines.append([p,end])
   }
   lines
}

fn _wire(list lines,list color,f64 width) {
   for pair in lines { solid.line(pair[0],pair[1],color,width) }
}

mut list _ticks=[]

fn _face_marks(list cut,list hit,list next) list {
   ;; Small inset slashes on the struck layer remain visible even when
   ;; the two silhouettes share the same supporting plane.
   def int axis=hit[1]!=next[1] ? 1 : (hit[0]!=next[0] ? 0 : 2)
   def int a=(axis+1)%3,b=(axis+2)%3
   def f64 lift=next[axis]>hit[axis] ? 0.508 : -0.508
   mut list marks=[]
   for p in cut {
      if p[axis]!=hit[axis] { continue }
      def u=[(float(p[0])+0.5)*FINE,SEA+(float(p[1])+0.5)*FINE,(float(p[2])+0.5)*FINE]
      u[axis]+=lift*FINE
      def v=[u[0],u[1],u[2]]
      u[a]-=0.082 u[b]-=0.082 v[a]+=0.082 v[b]+=0.082
      marks=marks.append([u,v])
   }
   marks
}

fn outline(dict d,dict body) {
   "Coral cuts, mint additions, gold surface tools. Hold to isolate one."
   d["cut_count"]=0 d["add_count"]=0 d["cut_lines"]=[]
   if !_aimed.contains("cell") { return }
   def str tool=d.get("brush","Block")
   def int radius=d.get("brush_radius",2),kind=d.get("brush_kind",1)
   def hit=_aimed["cell"],next=_aimed["next"]
   ;; Motion outside the largest possible footprint cannot affect _room.
   def f64 span=(tool=="Blueprint" ? 7.0 : stamps.sized(tool) ? float(2*radius+1) : 1.0)*FINE+0.185
   def bool near=abs(float(body["x"])-(float(next[0])+0.5)*FINE)<span &&
   abs(float(body["z"])-(float(next[2])+0.5)*FINE)<span
   def key=[_serial,hit,next,_aimed["can_break"],_aimed["can_place"],
      tool,radius,kind,near ? [body["x"],body["y"],body["z"],body.get("height",1.42)] : [],_fires.len]
   if key!=_preview_key {
      def cut=selection(tool,false,kind,body,radius),add=selection(tool,true,kind,body,radius)
      _cut_edges=_segments(stamps.edges(cut)) _add_edges=_segments(stamps.edges(add))
      _ticks=_face_marks(cut,hit,next)
      _cut_count=cut.len _add_count=add.len
      _preview_key=key
   }
   d["cut_count"]=_cut_count d["add_count"]=_add_count
   def bool surface=tool=="Paint" || tool=="Ignite"
   def bool left=d.get("mine_left",false),right=d.get("mine_right",false)
   def int guide=d.get("brush_guide",0)
   def bool show_cut=!right && (left || guide==1 || (guide==0 && (!surface || _add_count==0)))
   def bool show_add=!left && (right || guide!=1)
   if show_cut { d["cut_lines"]=_cut_edges }
   def style=[key,show_cut,show_add]
   if solid.replay("voxel-preview",style) { return }
   def int start=solid.mark()
   if show_cut {
      _wire(_cut_edges,tool=="Blueprint" ? [0.4,0.72,1.0,1.0] : [1.0,0.19,0.08,1.0],0.026)
      _wire(_ticks,[1.0,0.30,0.13,1.0],0.018)
   }
   if show_add { _wire(_add_edges,surface ? [1.0,0.67,0.06,1.0] : [0.09,1.0,0.72,1.0],0.014) }
   if (!show_cut || _cut_count==0) && (!show_add || _add_count==0) { _wire(_segments(stamps.edges([hit])),[0.52,0.54,0.6,1.0],0.014) }
   solid.keep("voxel-preview",style,start)
}

;; ---- Drawing --------------------------------------------------------------
mut int _coverage_frame=0
mut bool _coverage_dirty=true

fn _want(int level,int cx,int cz) {
   ;; Mark the finest finished chunks that cover the land without a gap.
   if level>_finest {
      def int kx=2*cx,kz=2*cz,ax=kx-load64(_origin,16*level-16),az=kz-load64(_origin,16*level-8)
      ;; A chunk that is still blending in finishes before it gives way.
      def int here=16*_slot(level,cx,cz)
      def f64 seen=_is(level,cx,cz) && load32(_shown,here+8)==_coverage_frame-1 ? load32_f32(_shown,here) : 0.0
      if ax>=0 && az>=0 && ax<_side && az<_side && (seen<=0.0 || seen>=1.0) &&
      _is(level-1,kx,kz) && _is(level-1,kx+1,kz) && _is(level-1,kx,kz+1) && _is(level-1,kx+1,kz+1) {
         _want(level-1,kx,kz) _want(level-1,kx+1,kz)
         _want(level-1,kx,kz+1) _want(level-1,kx+1,kz+1)
         return
      }
   }
   if _is(level,cx,cz) { store32(_shown,_coverage_frame,16*_slot(level,cx,cz)+8) }
}

fn _under(int level,int cx,int cz,bool wanted) bool {
   ;; Does a coarser chunk over this one stand in the picture, or is it meant to?
   mut int k=level+1,a=cx>>1,b=cz>>1
   while k<LEVELS {
      if _is(k,a,b) {
         def int at=16*_slot(k,a,b)
         if wanted ? load32(_shown,at+8)==_coverage_frame : load32_f32(_shown,at)>0.0 { return true }
      }
      k+=1 a=a>>1 b=b>>1
   }
   false
}

fn _fade_all() {
   ;; Move every chunk toward whether it is wanted. Two that trade places
   ;; run at one rate and use opposite halves of the noise, so the ground
   ;; between them stays closed (NY_BLOCK_FADE in lit.frag.glsl).
   def int now=ticks()
   mut f64 step=_faded>0 ? float(now-_faded)*0.000000001/FADE : 1.0
   if step>0.25 { step=0.25 }
   _faded=now
   def int count=LEVELS*_side*_side
   for slot in range(count) {
      if load64(_nodes,40*slot+16)!=2 { continue }
      def int at=16*slot
      def bool wanted=load32(_shown,at+8)==_coverage_frame
      def f64 was=load32_f32(_shown,at)
      if (wanted && was>=1.0) || (!wanted && was<=0.0) { continue }
      if (wanted && was<=0.0) || (!wanted && was>=1.0) {
         store32(_shown,_under(slot/(_side*_side),load64(_nodes,40*slot),load64(_nodes,40*slot+8),!wanted) ? 1 : 0,at+4)
      }
      mut f64 w=wanted ? was+step : was-step
      if w>1.0 { w=1.0 }
      if w<0.0 { w=0.0 }
      _coverage_dirty=true
      store32_f32(_shown,w,at)
   }
   if _ghosts.len>0 {
      mut list left=[]
      for g in _ghosts {
         def f64 w=float(g[5])-step
         if w>0.0 { g[5]=w left=left.append(g) }
         else {
            for k in range(2) { if is_dict(g[k]) { _retired=_retired.append([g[k],_frame]) } }
            _give_row(int(g[6]))
         }
      }
      _ghosts=left
   }
}

fn _in_view(f64 x,f64 y,f64 z,f64 wide,f64 tall) bool {
   ;; Is any of this upright box, `wide` along x and z, in front of all planes?
   def ptr p=_planes
   for i in range(6) {
      def f64 a=load64_f64(p,32*i),b=load64_f64(p,32*i+8),c=load64_f64(p,32*i+16)
      if a*x+b*y+c*z+load64_f64(p,32*i+24)+wide*(abs(a)+abs(c))+tall*abs(b)< -0.0001 { return false }
   }
   true
}

mut f64 _eye_x=0.0
mut f64 _eye_y=0.0
mut f64 _eye_z=0.0

fn eye(f64 x,f64 y,f64 z) {
   "Where the view is, in metres. From high up the land is drawn on a globe around it."
   _eye_x=x _eye_y=y _eye_z=z
}

fn _on_globe(f64 k,f64 x,f64 lo,f64 hi,f64 z,f64 half) bool {
   ;; _in_view for a chunk bent as lit.vert.glsl bends it.
   def f64 ox=x-_eye_x,oz=z-_eye_z,r=sqrt(ox*ox+oz*oz)+0.001,big=42000.0/k
   mut f64 a=r/big
   if a>2.4 { a=2.4 }
   def f64 wide=half*1.42
   ;; Past the horizon even the highest peak is hidden.
   if r-wide>big*0.5 && a-wide/big>1.0*_horizon(big,_eye_y)+_horizon(big,1500.0) { return false }
   def f64 s=sin(a),c=cos(a),h=sin(a*0.5),y=(lo+hi)*0.5
   def f64 far=(big+y)*s,drop=y*c-2.0*big*h*h
   def f64 tall=(hi-lo)*0.5,sag=wide*wide/big
   _in_view(_eye_x+ox/r*far,drop,_eye_z+oz/r*far,wide+tall*s+sag,tall+wide*s+sag)
}

fn _horizon(f64 big,f64 y) f64 {
   ;; Angle from under an eye at height y to its horizon.
   def f64 up=y>0.0 ? y : 0.0,t=sqrt(up*(2.0*big+up))/big
   atan2(t,1.0)
}

fn _sort() {
   ;; Sort what stands in view into its level's list, near levels first.
   def int count=LEVELS*_side*_side
   def bool cull=gfx.local_planes(_planes)
   def f64 bend=_ease(400.0,5000.0,_eye_y)
   for slot in range(count) {
      def int at=40*slot
      if load32_f32(_shown,16*slot)<=0.0 || load64(_nodes,at+16)!=2 || load64(_nodes,at+32)==0 { continue }
      def int level=slot/(_side*_side)
      def f64 span=float(CH)*FINE*float(1<<level),r=span*0.5
      def f64 lo=load32_f32(_bounds,slot*8),hi=load32_f32(_bounds,slot*8+4)
      if bend>0.0 && cull { if !_on_globe(bend,float(load64(_nodes,at))*span+r,lo,hi,float(load64(_nodes,at+8))*span+r,r) { continue } }
      elif cull && !_in_view(float(load64(_nodes,at))*span+r,(lo+hi)*0.5,float(load64(_nodes,at+8))*span+r,r+0.01,(hi-lo)*0.5+0.01) { continue }
      def ptr bucket=_visible+4*level*(_side*_side+1)
      def int n=load32(bucket,0)
      store32(bucket,slot,4*(n+1)) store32(bucket,n+1,0)
   }
}

fn reach() f64 {
   "How far the land is drawn, in metres."
   float(_side/2)*float(CH)*FINE*float(1<<(LEVELS-1))
}

mut bool _roofed=false
mut bool _snow=false

fn shelter(bool roofed,bool snow) {
   "What the eye's place means for the weather around it."
   _roofed=roofed _snow=snow
}

fn under_sky(f64 x,f64 y,f64 z) bool {
   "Whether rain can fall on a point: nothing of the land lies over it."
   if y<height(x,z)-0.8 { return false }
   def f64 e=_isle(x,z)
   e<=0.0 || y>_isle_bottom(x,z,e,_isle_top(x,z,e))
}

fn snowing(f64 x,f64 y,f64 z) bool {
   "Whether what falls at a point is snow."
   _cold(x,z,y)>0.60
}

fn draw(list world,f64 x,f64 z,f64 yaw,f64 pitch,bool under=false) int {
   "Draw visible ground near to far, using the active camera even in free view. Water waits for draw_water."
   _show(world,under,false)
}

fn draw_water(list world,bool under=false,bool ask=false) int {
   "Draw the water of the chunks `draw` last found in view, over the finished picture. With `ask`, only tell if there is any."
   ask ? (_nodes!=0 && (_wet || weather.noise_texture()>=0) ? 1 : 0) : _show(world,under,true)
}

mut int _painted= -1

fn _share(f64 seen,bool finer) int {
   ;; Rounding the complementary weights independently can leave a
   ;; one-code gap. Quantize the finer side once in both passes.
   def f64 weight=seen*seen*(3.0-2.0*seen)
   finer ? int(weight*127.0+0.5) : 127-int((1.0-weight)*127.0+0.5)
}

fn _lay(list world,list local,list model,dict built,f64 span,int cx,int cz,int sky,f64 seen,bool finer) {
   local[14]=float(cx)*span local[16]=float(cz)*span
   gfx.set_model_matrix(m.mat4_mul_into(world,local,model))
   def int share=_share(seen,finer)
   if share<=0 { return }
   built["alpha_u32"]=sky|(share<<24)|(finer ? 0 : 0x80000000)
   _=gfx.draw_mesh(built)
}

mut any _sheet=0

;; ---- Heights for the sun --------------------------------------------------
;; What stands in each column, for the three finest levels: the ground, and
;; the bottom and top of whatever hangs over it. The block shader walks from
;; a face toward the sun through these and finds its shadow (sunWalk in
;; lit.frag.glsl), so a cliff or a crown costs nothing twice.
def int SKY_LEVELS=3
mut int _heights= -1

;; Where the painted trees of the near chunks stand: a row for each chunk,
;; TREES texels wide. A row outlives its chunk until that has faded.
def int TREES=256
mut int _plants= -1
mut ptr _grown=0 ; [row+1, trees, tallest, spare] a slot of the near levels
mut list _rows=[] ; free rows
mut list _rows_left=[] ; [row, frame it was given back]

fn _open_plants() {
   if _plants>=0 || _heights<0 || !gfx.block_trees_ready() || common.env_lower("NY_VOXEL_TREES")=="0" { return }
   def int tall=SKY_LEVELS*_side*_side+192
   def int rows=tall>1024 ? 1024 : tall
   def ptr blank=zalloc(16*TREES*rows)
   _grown=zalloc(16*SKY_LEVELS*_side*_side)
   if !blank || !_grown { free(blank) free(_grown) _grown=0 return }
   _plants=gfx.texture_create_rgba(TREES,rows,blank,109,0,33071,33071,false)
   free(blank)
   _rows=[] _rows_left=[]
   for i in range(rows) { _rows=_rows.append(rows-1-i) }
}

fn _give_row(int row) { if row>0 { _rows_left=_rows_left.append([row-1,_frame]) } }

fn _take_row() int {
   if _rows.len==0 && _rows_left.len>0 && _frame-int(_rows_left[0][1])>3 {
      mut int n=0
      while n<_rows_left.len && _frame-int(_rows_left[n][1])>3 { _rows=_rows.append(_rows_left[n][0]) n+=1 }
      _rows_left=slice(_rows_left,n,_rows_left.len)
   }
   if _rows.len==0 { return -1 }
   def int row=int(_rows[_rows.len-1])
   _rows=slice(_rows,0,_rows.len-1)
   row
}

fn _keep_trees(ptr job,int slot) {
   ;; Main thread: the list of a finished chunk goes to its row.
   def int n=load64(job,200),at=16*slot
   if !_grown || slot>=SKY_LEVELS*_side*_side { return }
   _give_row(load32(_grown,at)) store64(_grown,0,at) store64(_grown,0,at+8)
   if n<=0 || _plants<0 { return }
   def int row=_take_row()
   if row<0 { return }
   def ptr list_=load64(job,192)
   mut int tall=0
   for i in range(n) { def int k=int(load32_f32(list_,16*i+12))&127 if k>tall { tall=k } }
   _=gfx.texture_update_part(_plants,0,row,n,1,list_)
   store32(_grown,row+1,at) store32(_grown,n,at+4) store32(_grown,tall,at+8)
}

fn _tree_item(int n,int level,int cx,int cz,int row,int count,int tall,f64 shown,bool finer,int sky) int {
   ;; One chunk of trees for gfx.block_trees; far ones spend fewer leaves.
   def int share=_share(shown,finer)
   if row<=0 || count<=0 || share<=0 { return n }
   def f64 span=float(CH)*FINE*float(1<<level),x=float(cx)*span,z=float(cz)*span
   def f64 dx=max(max(x-_eye_x,_eye_x-x-span),0.0),dz=max(max(z-_eye_z,_eye_z-z-span),0.0),d=sqrt(dx*dx+dz*dz)
   def ptr item=_run+32*n
   store32_f32(item,x,0) store32_f32(item,z,4)
   store32(item,sky|(share<<24)|(finer ? 0 : 0x80000000),8)
   store32(item,gfx.block_tree_vertices(0.25*float(tall),d),12)
   store32(item,count,16) store32(item,(_plants<<18)|((row-1)<<8),20)
   n+1
}

fn _show_trees(int sky) {
   if _plants<0 || _style==0 || !_grown { return }
   mut int n=0
   for level in range(SKY_LEVELS) {
      def ptr bucket=_visible+4*level*(_side*_side+1)
      for k in range(load32(bucket,0)) {
         def int slot=load32(bucket,4*(k+1)),at=16*slot
         n=_tree_item(n,level,load64(_nodes,40*slot),load64(_nodes,40*slot+8),load32(_grown,at),load32(_grown,at+4),load32(_grown,at+8),
            load32_f32(_shown,at),load32(_shown,at+4)==1,sky)
      }
   }
   for g in _ghosts {
      if n<LEVELS*_side*_side && g.len>6 { n=_tree_item(n,int(g[2]),int(g[3]),int(g[4]),int(g[6]),int(g[7]),int(g[8]),float(g[5]),true,sky) }
   }
   if n>0 { _=gfx.block_trees(_run,n) }
}

fn _tag(int cx,int cz) int {
   ;; Windows wrap: a column says which copy of the world it belongs to.
   def int n=_side
   (_ifloor(float(cx)/float(n))&15)|((_ifloor(float(cz)/float(n))&15)<<4)
}

fn _open_heights() {
   if _heights>=0 || !gfx.vk_available() || common.env_lower("NY_VOXEL_SUN")=="0" { return }
   def int wide=CH*_side
   def ptr blank=malloc(16*wide*wide*SKY_LEVELS)
   if !blank { return }
   for i in range(wide*wide*SKY_LEVELS) { store64(blank,0,16*i) store32_f32(blank,0.0,16*i+8) store32_f32(blank,-1.0,16*i+12) }
   _heights=gfx.texture_create_rgba(wide,wide*SKY_LEVELS,blank,109,0,33071,33071,false)
   free(blank)
}

fn _turf(int kind) bool { kind>=GRASS && kind<=LUSH }

fn _skyline(ptr job,ptr cells,ptr cols,int ny,int base,f64 cell,bool sky) {
   ;; Read the finished cells of a chunk, in metres above the sea.
   def ptr out=load64(job,160)
   for z in range(CH) { for x in range(CH) {
         def int c=(z+1)*NX+x+1,to=16*(z*CH+x)
         mut int y=0
         if !sky {
            y=int(tri.read_f(cols,LAYER+c))-base
            if y<1 { y=1 } if y>ny-1 { y=ny-1 }
            if _solid(cells,(y-1)*LAYER+c)==0 { while y>1 && _solid(cells,(y-1)*LAYER+c)==0 { y-=1 } }
            else { while y<ny-1 && _solid(cells,y*LAYER+c)!=0 { y+=1 } }
            store32_f32(out,float(y+base)*cell,to)
            ;; What grows there, in tenths of the window number: 1 turf on
            ;; the ground, 2 turf on what hangs over it.
            if _turf(load8(cells,(y-1)*LAYER+c)) { store32_f32(out,load32_f32(out,to+12)+0.1,to+12) }
         }
         mut int lo= -1,hi= -1
         while y<ny {
            if _solid(cells,y*LAYER+c)!=0 { if lo<0 { lo=y } hi=y+1 }
            y+=1
         }
         if lo>=0 {
            ;; An island over a tree: keep the higher roof, the ground stays.
            store32_f32(out,float(lo+base)*cell,to+4) store32_f32(out,float(hi+base)*cell,to+8)
            if _turf(load8(cells,(hi-1)*LAYER+c)) { store32_f32(out,load32_f32(out,to+12)+0.2,to+12) }
         }
      } }
}

fn _roll(ptr job,ptr g,int tall) {
   ;; The streamed heights under sloped ground, with its turf marked.
   ;; The tenths of the window number tell what grows, 0.04 more that the
   ;; ground runs smoothly between the columns.
   def ptr out=load64(job,160)
   for z in range(CH) { for x in range(CH) {
         def int c=(z+1)*RIM+x+1,to=16*(z*CH+x)
         def f64 h=0.25*(tri.read_f(g,c)+tri.read_f(g,c+1)+tri.read_f(g,c+RIM)+tri.read_f(g,c+RIM+1))
         def f64 low=_floor(job,x,z,tall,h)
         store32_f32(out,low-SEA,to)
         if low<h { continue }
         store32_f32(out,load32_f32(out,to+12)+0.04,to+12)
         if tri.read_f(g,2*RIMS+c)>0.3 { store32_f32(out,load32_f32(out,to+12)+0.1,to+12) }
      } }
}

fn _stand(ptr hull,ptr job,ptr v) {
   ;; One drawn face as two solid triangles.
   def f64 span=float(CH)*FINE,ox=float(load64(job,8))*span,oz=float(load64(job,16))*span
   for k in range(2) {
      def ptr b=v+64*(k+1),c=v+64*(k+2)
      _=tri.add(hull,ox+load32_f32(v,0),load32_f32(v,4),oz+load32_f32(v,8),ox+load32_f32(b,0),load32_f32(b,4),oz+load32_f32(b,8),
         ox+load32_f32(c,0),load32_f32(c,4),oz+load32_f32(c,8),MARK)
   }
}

fn _trunk(ptr hull,ptr job,int model,f64 x,f64 y,f64 z) {
   ;; The bark of a tree is solid, its leaves are not.
   def ptr from=flora.faces(model,0)
   for k in range(flora.face_count(model,0)) {
      def ptr f=from+36*k
      if load32(f,8)!=1 || load32(f,0)==1 { continue }
      def int axis=load32(f,0)
      def f64 od=axis==0 ? x : z,ou=axis==0 ? y : x,ov=axis==0 ? z : y
      _hull_quad(hull,job,axis,load32(f,4),od+load32_f32(f,16),ou+load32_f32(f,20),ov+load32_f32(f,24),ou+load32_f32(f,28),ov+load32_f32(f,32))
   }
}

fn surface(int kind= -1) int {
   "The style of the land: 0 voxel, 1 natural. Setting it applies at once, while the old chunks stay on screen."
   if kind>=0 && min(kind,1)!=_style { _wanted["style"]=float(min(kind,1)) _=_apply_world() }
   _style
}

fn _shade_round(ptr job,f64 x,f64 z,f64 y,int seed,int model,f64 cell) {
   ;; The shade of a painted tree: a round crown with a loose, leafy rim.
   def ptr out=load64(job,160)
   def int kind=model/10
   def f64 tall=flora.top(model),r=tall*(kind==flora.ACACIA ? 0.42 : (kind==flora.SPRUCE ? 0.20 : (kind==flora.POPLAR ? 0.21 : 0.33)))
   def f64 lo=y-SEA+tall*(kind==flora.SPRUCE ? 0.22 : 0.46),hi=y-SEA+tall
   def int reach_=int(1.2*r/cell)+1,cx0=int(x/cell),cz0=int(z/cell)
   for j in range(2*reach_+1) { for i in range(2*reach_+1) {
         def int cx=cx0+i-reach_,cz=cz0+j-reach_
         if cx<0 || cz<0 || cx>=CH || cz>=CH { continue }
         def f64 u=(float(cx)+0.5)*cell-x,v=(float(cz)+0.5)*cell-z,d=sqrt(u*u+v*v)/r
         def f64 a=d>0.001 ? u/(d*r) : 1.0
         if d>0.93+0.12*sin(5.0*a+float(seed&31))+0.30*(_unit(cx+(seed&63),cz+((seed>>6)&63),29)-0.5) { continue }
         ;; A dome: the rim of the crown hangs lower than its top.
         def f64 dome=sqrt(max(0.0,1.0-0.8*d*d))
         def int to=16*(cz*CH+cx)
         store32_f32(out,lo,to+4) if load32_f32(out,to+8)<lo+(hi-lo)*dome { store32_f32(out,lo+(hi-lo)*dome,to+8) }
      } }
}

fn _canopy(ptr job,f64 x,f64 z,f64 y,int model,f64 cell) {
   ;; Trees that are meshes, not cells, still shade the ground.
   def ptr out=load64(job,160),grid=flora.code(model,2)
   def f64 lo=y-SEA+0.25*flora.top(model),hi=y-SEA+flora.top(model)
   def int n=int(2.0/cell+0.5),wide=10*(n<1 ? 1 : n),by=n<1 ? 1 : n
   def int px=int(x/cell)-wide/2,pz=int(z/cell)-wide/2,at=((flora.low(model)+flora.high(model))/2>>2)*100
   for j in range(wide) { for i in range(wide) {
         def int cx=px+i,cz=pz+j
         if cx<0 || cz<0 || cx>=CH || cz>=CH || load8(grid,at+(j/by)*10+i/by)==0 { continue }
         def int to=16*(cz*CH+cx)
         store32_f32(out,lo,to+4) if load32_f32(out,to+8)<hi { store32_f32(out,hi,to+8) }
      } }
}

fn veil(list world,bool under) {
   "Lay cloud and rain over the finished picture. Call after everything solid and the water."
   if !_nodes || under || weather.noise_texture()<0 { return }
   def int depth=gfx.veil_depth()
   if depth<0 { return }
   if !is_dict(_sheet) {
      def ptr verts=zalloc(256),index=malloc(24)
      if !verts || !index { free(verts) free(index) return }
      for i in range(4) {
         _=store_vertex64_typed(verts,i,i==1 || i==2 ? 1.0 : -1.0,i>1 ? 1.0 : -1.0,0.0,0.0,0.0,0xffffffff,0,0.0,1.0,0.0)
      }
      for i in range(6) { store32(index,i<3 ? i : (i==3 ? 0 : i-2),4*i) }
      _sheet=_mesh(verts,1,index)
      if !is_dict(_sheet) { return }
      _sheet["veil"]=true
   }
   gfx.block_view(true,weather.noise_texture()|(depth<<16),_words())
   gfx.set_unlit(true)
   gfx.set_model_matrix(world)
   _sheet["alpha_u32"]=_sky_bits(false)|0x7f000000
   _=gfx.draw_mesh(_sheet)
   gfx.block_view(false)
}

fn _words() int {
   ;; Reach is a multiple of 4096 m. Keep the high byte in 512 m units
   ;; and use the next byte for snow without enlarging the push constants.
   def int far=int(reach()/512.0)
   def int depth=int(255.0*weather.snow_layer(1,_snow,weather.cloud_cover(),ticks())+0.5)
   def int tex=weather.spectral ? spectrum.texture() : -1
   def int sea=tex>=0 && tex<1024 ? (tex+1)<<2 : 0
   def int moving=weather.showers() ? 8192 : 0
   (weather.fog<<14)|moving|sea|((far>255 ? 255 : far)<<24)|(depth<<16)|(_roofed ? 1 : 0)|(_snow ? 2 : 0)
}

fn _sky_bits(bool under) int {
   ;; The wind clock (64 Hz, 1024 s loop) and the cover, above the alpha mode.
   ((int(weather.advance(ticks())*64.0)&65535)<<8)|(int(weather.cloud_cover()*31.0+0.5)<<3)|(under ? 4 : 0)
}

fn _gather_run(int sky,bool water) int {
   ;; -1 when a chunk in view has no draw record, as on OpenGL.
   mut int n=0
   for level in range(LEVELS) {
      def ptr bucket=_visible+4*level*(_side*_side+1)
      def f64 span=float(CH)*FINE*float(1<<level)
      for k in range(load32(bucket,0)) {
         def int slot=load32(bucket,4*(k+1)),at=40*slot
         if !water && !_wet && is_dict(_waters[slot]) { _wet=true }
         mut ptr slab=load64(_slabs,16*slot+(water ? 8 : 0))
         if !slab {
            def built=water ? _waters[slot] : _meshes[slot]
            if is_dict(built) {
               ;; Ask again before giving up: one missing record sends every
               ;; chunk in view through the slow path.
               slab=gfx.mesh_slab(built)
               if !slab { return -1 }
               store64(_slabs,slab,16*slot+(water ? 8 : 0))
            }
         }
         if !slab {
            continue
         }
         def bool finer=load32(_shown,16*slot+4)==1
         def int share=_share(load32_f32(_shown,16*slot),finer)
         if share<=0 { continue }
         def ptr item=_run+32*n
         store64(item,slab,0)
         store32(item,sky|(share<<24)|(finer ? 0 : 0x80000000),8)
         store32_f32(item,float(load64(_nodes,at))*span,12)
         store32_f32(item,0.0,16)
         store32_f32(item,float(load64(_nodes,at+8))*span,20)
         n+=1
      }
   }
   n
}

fn _show(list world,bool under,bool water) int {
   if !_nodes { return 0 }
   daylight.mark()
   ;; Opaque materials have no cutoff or occlusion map. Pack the wind
   ;; clock (64 Hz, 1024 s loop) and cloud cover above the alpha mode.
   def int sky=_sky_bits(under)
   def int noise=weather.noise_texture()>=0 ? weather.noise_texture() : 0xffff
   gfx.block_view(true,noise|(weather.foam ? 0 : 65536)|((_heights+1)<<17)|((_shape_id==6 ? 3 : 2*_style)<<29),_words())
   gfx.set_unlit(true)
   gfx.set_model_matrix(world)
   if !water {
      _wet=false
      for level in range(LEVELS) { store32(_visible,0,4*level*(_side*_side+1)) }
      def int ox=load64(_origin,16*LEVELS-16),oz=load64(_origin,16*LEVELS-8)
      if _painted!=_frame {
         ;; A second view in the same frame, through a gate, shares the blend.
         ;; A settled clipmap keeps its coverage across camera turns.
         ;; Frustum culling below remains per view, including portals.
         if _coverage_dirty || _ghosts.len>0 {
            _coverage_dirty=false _coverage_frame+=1
            for j in range(_side) { for i in range(_side) { _want(LEVELS-1,ox+i,oz+j) } }
            _fade_all()
         } else { _faded=ticks() }
         _painted=_frame
      }
      _sort()
   }
   def local=m.mat4_identity(),model=m.mat4_identity()
   ;; Near to far, in one run where the renderer has one.
   mut int drawn=_gather_run(sky,water)
   def bool ran=drawn==0 || (drawn>0 && gfx.block_run(_run,drawn))
   if !ran { drawn=0 }
   for level in range(LEVELS) {
      if ran { break }
      def ptr bucket=_visible+4*level*(_side*_side+1)
      def f64 span=float(CH)*FINE*float(1<<level)
      for k in range(load32(bucket,0)) {
         def int slot=load32(bucket,4*(k+1)),at=40*slot
         def built=water ? _waters[slot] : _meshes[slot]
         if !water && is_dict(_waters[slot]) { _wet=true }
         if !is_dict(built) { continue }
         _lay(world,local,model,built,span,load64(_nodes,at),load64(_nodes,at+8),sky,load32_f32(_shown,16*slot),load32(_shown,16*slot+4)==1)
         drawn+=1
      }
   }
   ;; The meadow's own grass, planted on the streamed heights. Near blades have
   ;; three joints, 15 corners; those further out are fans of nine.
   if !water && _heights>=0 && !_roofed { _=gfx.block_grass(sky,220*220*15,420*420*9) }
   if !water { _show_trees(sky) }
   for g in _ghosts {
      def built=water ? g[1] : g[0]
      if !is_dict(built) { continue }
      _lay(world,local,model,built,float(CH)*FINE*float(1<<int(g[2])),int(g[3]),int(g[4]),sky,float(g[5]),true)
      drawn+=1
   }
   gfx.block_view(false)
   gfx.set_model_matrix(world)
   drawn
}
