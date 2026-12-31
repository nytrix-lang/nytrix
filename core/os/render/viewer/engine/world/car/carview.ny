;; Keywords: car draw meshes glass cracks dents panels
;; Everything the eye sees of the car: the generated meshes on the GPU, the
;; joints that move them (wheels, doors, wheel, lever, pedals), dents pressed
;; into the panels, glass that cracks and bursts, and rounds' holes. The
;; rules that decide when any of it happens live in wreck.ny. One car at a time
;; is current; take and give swap in another with its own dents and glass.
module core.os.render.viewer.engine.world.car.carview(checkpoint,restore,take,give,char,wheel_fly,pose,style,bake,draw_baked,release_baked,prepare,exterior,release,ready,groups,centre,half,paint,rims,show,hidden,gone,swing,fly,
   dent,crack,shatter,glass_step,pane_state,mend,puncture,ray,draw,draw_glass,frame,lit,is_lit,dim,full,lenses,detach_lamps,pipes,local_ray,PANELS,PANES,point_out)
use core
use core.str as str
use core.math (sin,cos,sqrt,abs)
use core.tbuf (f64buf_new)
use core.math.physics.bvh (read_f,write_f,low,high)
use core.math.physics.vehicle as car
use core.math.physics.vehicle_spec as spec
use core.os.render as gfx
use core.os.render.viewer.base.shared (store_vertex64_typed)
use core.os.render.viewer.base.shared.utils as render_utils
use core.os.render.viewer.graphics.geometry.matrix as matrix
use core.os.render.viewer.graphics.geometry.car as shape
use core.os.render.viewer.engine.world.car.cartrim as trim
use core.os.render.viewer.engine.world.car.parked as parked
use core.os.render.viewer.engine.world.car.bodies as bodies

;; Pieces that take dents, and those of them that can come off.
fn PANELS() list { return ["bonnet","boot","door_l","door_r","fender_l","fender_r","bumper_f","bumper_r","wing","mirror_l","mirror_r","skirt_l","skirt_r","flap_l","flap_r"] }

fn PANES() list { return ["glass_front","glass_rear","glass_door_l","glass_door_r","glass_quarter_l","glass_quarter_r"] }
mut list _cv_parts=[]
mut int _covered=0
mut dict _cv_groups={}
mut ptr _cv_world=0
mut ptr _cv_frame=0
mut ptr _cv_verts=0
mut ptr _cv_lines=0
mut int _cv_lined=0

;; How burnt the car is, 0 to 1, and its wheels that came off: pose, quaternion.
mut f64 _cv_soot=0.0
mut list _cv_rolling=[[],[],[],[]]
mut int _cv_paint=0
mut int _cv_rims=0
mut int _cv_style=0
mut list _cv_set=["Beadlock","beadlock","rim","tyre"]

;; While a parked copy is baked, drawn parts collect here instead.
mut bool _cv_baking=false
mut dict _cv_pile={}
mut list _cv_local=[]
mut list _cv_base=[]
mut list _cv_mat=[]
mut list _cv_turn=[]
mut list _cv_holes=[]
def int CRACKS=1400
def int GLASS_VERTS=15000

;; Flying glass: place, speed, axis, rate, angle, age, two corners, the road.
def int SHARDS=480
def int SHARD=19
def int TEETH=260
mut ptr _cv_shards=0
mut list _cv_pipes=[]
mut list _cv_spots=[]
mut ptr _cv_teeth=0
mut int _cv_toothed=0
mut int _cv_flown=0

fn take() list {
   "Everything about the current car, handed over. None is current afterwards."
   def list all=[_cv_parts,_covered,_cv_groups,_cv_world,_cv_frame,_cv_verts,_cv_lines,_cv_lined,_cv_paint,_cv_rims,_cv_style,_cv_set,
      _cv_base,_cv_holes,_cv_shards,_cv_pipes,_cv_spots,_cv_teeth,_cv_toothed,_cv_flown,_cv_soot,_cv_rolling,shape.hold()]
   _cv_parts=[] _covered=0 _cv_groups={} _cv_world=0 _cv_frame=0 _cv_verts=0 _cv_lines=0 _cv_lined=0
   _cv_paint=0 _cv_rims=0 _cv_base=matrix.mat4_identity() _cv_holes=[] _cv_shards=0 _cv_pipes=[] _cv_spots=[] _cv_teeth=0
   _cv_toothed=0 _cv_flown=0 _cv_soot=0.0 _cv_rolling=[[],[],[],[]]
   all
}

fn give(list all) {
   "Make a car that was handed over the current one."
   if all.len!=23 { return }
   _cv_parts=all[0] _covered=int(all[1]) _cv_groups=all[2] _cv_world=all[3] _cv_frame=all[4] _cv_verts=all[5] _cv_lines=all[6]
   _cv_lined=int(all[7]) _cv_paint=int(all[8]) _cv_rims=int(all[9]) _cv_style=int(all[10]) _cv_set=all[11]
   _cv_base=all[12] _cv_holes=all[13] _cv_shards=all[14] _cv_pipes=all[15] _cv_spots=all[16] _cv_teeth=all[17]
   _cv_toothed=int(all[18]) _cv_flown=int(all[19]) _cv_soot=float(all[20]) _cv_rolling=all[21]
   shape.resume(all[22])
}

fn ready() bool { _cv_parts.len>0 }

fn groups() dict { _cv_groups }

fn _byte(f64 x) int { int(low(1.0,high(0.0,x))*255.0+0.5) }

fn _pack(f64 r,f64 g,f64 b,f64 a) int { _byte(r)|(_byte(g)<<8)|(_byte(b)<<16)|(_byte(a)<<24) }

;; Roughness and metalness of each finish.
fn _surface(int finish) int {
   if finish==trim.LENS { return 0x00001ae8 }
   if finish==shape.GLASS { return 0x00002730 }
   if finish==shape.PAINT { return 0x00004410 }
   if finish==shape.METAL { return 0x000058d8 }
   if finish==shape.RUBBER { return 0x0000e000 }
   if finish==shape.CLOTH { return 0x0000e400 }
   if finish==shape.LAMP { return 0x00002800 }
   if finish==shape.ALLOY { return 0x00005020 }
   0x0000a000
}

fn _buffer(dict part) ptr {
   ;; The vertices of a part as the renderer reads them, in its colours now.
   def int n=int(part["n"]),ink=shape.BODY_INK()&0xffffff,finish=int(part["finish"])
   def ptr p=part["pos"],m=part["nor"],c=part["col"]
   def ptr out=malloc(n*gfx.VERTEX_STRIDE)
   def bool painted=finish==shape.PAINT && _cv_paint!=0,rim=finish==shape.ALLOY && _rim_group(to_str(part["group"])) && _cv_rims!=0
   mut int i=0
   while i<n {
      mut int col=int(load32(c,4*i))
      if painted && (col&0xffffff)==ink { col=_cv_paint }
      if rim { col=_cv_rims }
      if _cv_soot>0.0 {
         ;; Burnt through in patches: ash over what is left of the colour.
         def f64 u=read_f(p,3*i),w=read_f(p,3*i+1),q=read_f(p,3*i+2)
         def f64 patch=0.5+0.5*sin(5.3*u+3.7*q+1.9*sin(4.1*w+2.3*q)),k=1.0-_cv_soot*(0.93-0.10*patch),ash=_cv_soot*(0.016+0.030*patch)
         col=_pack(k*float(col&255)/255.0+ash*1.12,k*float((col>>8)&255)/255.0+ash,k*float((col>>16)&255)/255.0+ash*0.94,1.0)
      }
      store_vertex64_typed(out,i,read_f(p,3*i),read_f(p,3*i+1),read_f(p,3*i+2),0.0,0.0,col,-1,read_f(m,3*i),read_f(m,3*i+1),read_f(m,3*i+2))
      i+=1
   }
   out
}

fn _rim_group(str name) bool {
   name=="moto_f" || name=="moto_r" || str.startswith(name,"rim")
}

fn _upload(dict part) {
   if _cv_baking { return }
   if int(part["finish"])==shape.GLASS { return }
   def ptr v=_buffer(part)
   def old=part.get("mesh",0)
   def mesh=gfx.mesh_create_indexed(v,int(part["n"]),part["idx"],3*int(part["tris"]),{"storage":"static","index_type_u32":true,"vc_mode":1})
   free(v)
   if !is_dict(mesh) { return }
   ;; The mesh keeps the pointers it was built from and frees them with
   ;; itself. These are ours, so take them back or they are freed twice.
   mesh["ptr"]=0 mesh["idx_ptr"]=0
   mesh["tex_id"]= -1 mesh["vc_mode"]=1
   mesh["base_color_u32"]=0xffffffff
   mesh["material_u32"]=_surface(int(part["finish"]))
   mesh["material_slab"]=part["slab"]
   part["mesh"]=mesh
   if is_dict(old) { old["material_slab"]=0 _=gfx.mesh_retire(old) }
}

fn exterior(int shell) {
   if _covered==shell { return }
   if ready() { release() }
   prepare(shell)
}

fn prepare(int covered=0) {
   "Build the car once and send it to the GPU."
   if _cv_parts.len>0 { return }
   _covered=covered
   mut dict kept={}
   if !_cv_baking { kept=bodies.fetch(covered) }
   if kept.len>0 {
      _cv_parts=kept["parts"]
      shape.adopt(covered,kept["model"],kept["spots"],_cv_parts)
   } else {
      def list stock=shape.build(covered,_cv_baking ? _cv_style : -1)
      _cv_parts=trim.fit(stock,covered,shape.imported())
      if !_cv_baking { bodies.keep(covered,_cv_parts,shape.spots(),shape.imported()) }
   }
   _cv_groups={}
   if !_cv_baking {
      _cv_world=f64buf_new(16) _cv_frame=f64buf_new(12)
      _cv_verts=malloc(GLASS_VERTS*gfx.VERTEX_STRIDE) _cv_lines=f64buf_new(7*CRACKS) _cv_lined=0
   }
   _cv_local=matrix.mat4_identity() _cv_base=matrix.mat4_identity() _cv_mat=matrix.mat4_identity() _cv_turn=matrix.mat4_identity()
   _cv_spots=shape.spots() _cv_pipes=shape.PIPES(covered)
   gfx.upload_begin()
   for part in _cv_parts {
      def str g=to_str(part["group"])
      if !_cv_groups.contains(g) { _cv_groups[g]={"name":g,"parts":[],"off":false,"bent":false,"hide":false,"lit":false,"broken":0.0,"swing":[],"at":[],"lo":[9.0,9.0,9.0],"hi":[-9.0,-9.0,-9.0]} }
      def group=_cv_groups[g]
      group["parts"]=group["parts"].append(part)
      ;; A static copy needs the named groups for wheel and control poses.
      ;; It never dents, toggles lamps or allocates a live material slab.
      if _cv_baking { continue }
      def int n=int(part["n"]),finish=int(part["finish"])
      def ptr rest=f64buf_new(3*n)
      memcpy(rest,part["pos"],24*n)
      part["rest"]=rest
      part["slab"]=render_utils.pack_material_slab({"base_color_u32":0xffffffff,"material_u32":_surface(finish),"tex_id":-1})
      ;; The top byte is how bright, in quarters: too much turns any colour white.
      part["glow"]=finish==shape.LAMP ? render_utils.pack_material_slab({"base_color_u32":0xffffffff,"material_u32":_surface(finish),"tex_id":-1,"emissive_u32":part["group"]=="rotor" || part["group"]=="wing_stop_l" || part["group"]=="wing_stop_r" || part["group"]=="lamp_tail_l" || part["group"]=="lamp_tail_r" ? 0x0c0305ff : (part["group"]=="signal_l" || part["group"]=="signal_r" ? 0x140058ff : 0x0ce0f2ff)}) : 0
      ;; Tail lamps burn low with the headlamps and full under braking.
      part["dim"]=finish==shape.LAMP ? render_utils.pack_material_slab({"base_color_u32":0xffffffff,"material_u32":_surface(finish),"tex_id":-1,"emissive_u32":0x020305ff}) : 0
      _upload(part)
      mut f64 x0=float(group["lo"][0]),y0=float(group["lo"][1]),z0=float(group["lo"][2]),x1=float(group["hi"][0]),y1=float(group["hi"][1]),z1=float(group["hi"][2])
      mut int i=0
      while i<3*n {
         def f64 x=read_f(rest,i),y=read_f(rest,i+1),z=read_f(rest,i+2)
         if x<x0 { x0=x } if x>x1 { x1=x }
         if y<y0 { y0=y } if y>y1 { y1=y }
         if z<z0 { z0=z } if z>z1 { z1=z }
         i+=3
      }
      group["lo"]=[x0,y0,z0] group["hi"]=[x1,y1,z1]
   }
   gfx.upload_end()
}

fn release() {
   for part in _cv_parts {
      def mesh=part.get("mesh",0)
      if is_dict(mesh) { mesh["material_slab"]=0 _=gfx.mesh_destroy(mesh) }
      for k in ["rest","slab","glow","dim","ash"] { def ptr p=part.get(k,0) if p { free(p) } }
   }
   shape.release(_cv_parts)
   _cv_parts=[] _cv_groups={} _cv_holes=[] _cv_spots=[] _cv_pipes=[]
   for p in [_cv_world,_cv_frame,_cv_verts,_cv_lines,_cv_shards,_cv_teeth] { if p { free(p) } }
   _cv_world=0 _cv_frame=0 _cv_verts=0 _cv_lines=0 _cv_lined=0
   _cv_shards=0 _cv_teeth=0 _cv_toothed=0 _cv_soot=0.0 _cv_rolling=[[],[],[],[]]
}

fn centre(str g) list {
   def group=_cv_groups[g]
   def a=group["lo"],b=group["hi"]
   return [0.5*(float(a[0])+float(b[0])),0.5*(float(a[1])+float(b[1])),0.5*(float(a[2])+float(b[2]))]
}

fn half(str g) list {
   def group=_cv_groups[g]
   def a=group["lo"],b=group["hi"]
   return [0.5*(float(b[0])-float(a[0])),0.5*(float(b[1])-float(a[1])),0.5*(float(b[2])-float(a[2]))]
}

fn paint(list rgb) {
   "Respray the panels."
   _cv_paint=rgb.len==3 ? _pack(float(rgb[0]),float(rgb[1]),float(rgb[2]),1.0) : 0
   gfx.upload_begin()
   for part in _cv_parts { if int(part["finish"])==shape.PAINT { _upload(part) } }
   gfx.upload_end()
}

fn rims(list rgb) {
   _cv_rims=rgb.len==3 ? _pack(float(rgb[0]),float(rgb[1]),float(rgb[2]),1.0) : 0
   for part in _cv_parts { if _rim_group(to_str(part["group"])) { _upload(part) } }
}

fn char(f64 much) {
   "Burn the paint, the trim and the tyres black, 0 to 1."
   if much==_cv_soot { return }
   _cv_soot=much
   for part in _cv_parts {
      if int(part["finish"])==shape.GLASS { continue }
      if much>0.0 && !part.get("ash",0) { part["ash"]=render_utils.pack_material_slab({"base_color_u32":0xffffffff,"material_u32":0x0000e200,"tex_id":-1}) }
      _upload(part)
   }
}

fn wheel_fly(int i,list at) { "World pose of a wheel that came off; [] when it is back on." _cv_rolling[i]=at }

fn style(int n) { "Which of shape.WHEELS is fitted." _cv_style=n _cv_set=shape.WHEELS()[n<0 || n>=shape.WHEELS().len ? 0 : n] }

fn show(str g,bool on) { if _cv_groups.contains(g) { _cv_groups[g]["hide"]=!on } }

fn hidden(str g) bool { !_cv_groups.contains(g) || bool(_cv_groups[g]["hide"]) || bool(_cv_groups[g]["off"]) }

fn gone(str g,bool off) { if _cv_groups.contains(g) { _cv_groups[g]["off"]=off _cv_groups[g]["at"]=[] } }

fn is_lit(str g) bool { _cv_groups.contains(g) && (bool(_cv_groups[g]["lit"]) || bool(_cv_groups[g].get("low",false))) }

fn dim(str g,bool on) { "Burn low when not lit in full." if _cv_groups.contains(g) { _cv_groups[g]["low"]=on } }

fn full(str g) bool { _cv_groups.contains(g) && bool(_cv_groups[g]["lit"]) }

fn pipes() list { _cv_pipes }

fn detach_lamps(str panel) {
   ;; Both sides share a holder. A signal group can span two panels,
   ;; so retain it if any of its lenses still has a mounting.
   for spot in _cv_spots {
      if spot[8]!=panel { continue }
      def str left=spot[0]
      mut bool keep=false
      for other in _cv_spots { if other[0]==left && other[8]!=panel && !hidden(other[8]) { keep=true } }
      if keep { continue }
      for g in [left,left[:left.len-2]+"_r"] { gone(g,true) lit(g,false) dim(g,false) }
   }
}

fn lenses(str g) list {
   "Every lens of a lamp group: [x,y,z,nx,ny,nz,size]. The middle of the group when the body names none."
   def bool right=g.len>2 && g[g.len-2:]=="_r"
   def str left=right ? g[:g.len-2]+"_l" : g
   mut list out=[]
   for q in _cv_spots { if q[0]==left && !hidden(q[8]) { out=out.append([right ? -float(q[1]) : q[1],q[2],q[3],right ? -float(q[4]) : q[4],q[5],q[6],q[7]]) } }
   if out.len==0 && !hidden(g) {
      def c=centre(g),h=half(g)
      out=out.append([c[0],c[1],c[2],0.0,0.0,float(c[2])>0.0 ? 1.0 : -1.0,low(0.12,high(float(h[0]),float(h[1])))])
   }
   out
}

fn lit(str g,bool on) { if _cv_groups.contains(g) { _cv_groups[g]["lit"]=on } }

fn swing(str g,int axis,f64 angle,list pivot) {
   "Turn a piece about a local axis through a pivot; angle 0 puts it back."
   if !_cv_groups.contains(g) { return }
   def list old=_cv_groups[g]["swing"]
   if angle==0.0 && old.len==0 { return }
   if old.len==3 && angle!=0.0 {
      if int(old[0])==axis && float(old[1])==angle && old[2]==pivot { return }
      old[0]=axis old[1]=angle old[2]=pivot
   } else { _cv_groups[g]["swing"]=angle==0.0 ? [] : [axis,angle,pivot] }
}

fn fly(str g,list at) { "World pose [position, quaternion] of a piece that came off, about its centre." if _cv_groups.contains(g) { _cv_groups[g]["at"]=at } }

;; ---- Matrices -------------------------------------------------------------------
fn _from_quat(list m,f64 x,f64 y,f64 z,f64 w,f64 px,f64 py,f64 pz) {
   m[2]=1.0-2.0*(y*y+z*z) m[3]=2.0*(x*y+z*w) m[4]=2.0*(x*z-y*w)
   m[6]=2.0*(x*y-z*w) m[7]=1.0-2.0*(x*x+z*z) m[8]=2.0*(y*z+x*w)
   m[10]=2.0*(x*z+y*w) m[11]=2.0*(y*z-x*w) m[12]=1.0-2.0*(x*x+y*y)
   m[14]=px m[15]=py m[16]=pz
}

fn _axis_turn(list m,int axis,f64 a,f64 px,f64 py,f64 pz) {
   ;; Rotation about a local axis through a pivot.
   def f64 c=cos(a),s=sin(a)
   m[2]=axis==0 ? 1.0 : c m[3]=axis==2 ? s : 0.0 m[4]=axis==1 ? -s : 0.0
   m[6]=axis==2 ? -s : 0.0 m[7]=axis==1 ? 1.0 : c m[8]=axis==0 ? s : 0.0
   m[10]=axis==1 ? s : 0.0 m[11]=axis==0 ? -s : 0.0 m[12]=axis==2 ? 1.0 : c
   m[14]=px-(float(m[2])*px+float(m[6])*py+float(m[10])*pz)
   m[15]=py-(float(m[3])*px+float(m[7])*py+float(m[11])*pz)
   m[16]=pz-(float(m[4])*px+float(m[8])*py+float(m[12])*pz)
}

fn frame(ptr v) {
   "Take the drawn pose of the car for this frame."
   def int s=car.SHOW
   if _cv_base.len==0 { _cv_base=matrix.mat4_identity() }
   _from_quat(_cv_base,read_f(v,s+3),read_f(v,s+4),read_f(v,s+5),read_f(v,s+6),read_f(v,s),read_f(v,s+1),read_f(v,s+2))
   if read_f(v,spec.MOTORCYCLE)>0.5 {
      def m=matrix.mat4_identity()
      _axis_turn(m,2,car.bank(v),0.0,-0.52,0.0)
      _cv_base=matrix.mat4_mul(_cv_base,m)
   }
   ;; The cast precedes integration. Project the displayed hub onto its
   ;; contact plane so the tread, shadow and picking ray share one pose.
   for i in range(4) {
      def int w=car.wheel(i)
      if read_f(v,w+8)<0.5 || read_f(v,w+26)>0.5 { continue }
      def f64 x=read_f(v,spec.MOTORCYCLE)>0.5 ? 0.0 : (i%2==0 ? 1.0 : -1.0)*read_f(v,i<2 ? spec.TRACK_F : spec.TRACK_R)
      def p=point_out(x,car.mount(v),read_f(v,i<2 ? spec.BASE_F : spec.BASE_R))
      mut f64 distance= -car.radius(v,i),lean=0.0
      for k in range(3) {
         def f64 n=read_f(v,w+12+k)
         distance+=(float(p[k])-read_f(v,w+9+k))*n
         lean+=float(_cv_base[6+k])*n
      }
      if lean>0.35 { write_f(v,w+27,low(read_f(v,spec.TRAVEL),high(-0.05,distance/lean))) }
   }
}

fn pose() list { "The drawn car's matrix, a copy." matrix.mat4_mul(matrix.mat4_identity(),_cv_base) }

fn point_out(f64 x,f64 y,f64 z) list {
   "A point of the drawn car in the world."
   def m=_cv_base
   return [float(m[14])+float(m[2])*x+float(m[6])*y+float(m[10])*z,float(m[15])+float(m[3])*x+float(m[7])*y+float(m[11])*z,float(m[16])+float(m[4])*x+float(m[8])*y+float(m[12])*z]
}

;; ---- Damage ------------------------------------------------------------------------
fn _hash(int n) f64 { float(((n*1103515245+12345)>>8)&65535)/65535.0 }

fn dent(f64 x,f64 y,f64 z,f64 nx,f64 ny,f64 nz,f64 depth,f64 reach) list {
   "Press the panels in along n around a point of the car. Returns the pieces it moved, most first."
   mut list moved=[]
   if depth<=0.0 || reach<=0.0 { return moved }
   def f64 margin=reach+0.38,inv=1.0/(reach*reach)
   for g in PANELS().append("frame").append("radiator").append("shell").append("nose").append("wipers") {
      if !_cv_groups.contains(g) || bool(_cv_groups[g]["off"]) { continue }
      def lo=_cv_groups[g]["lo"],hi=_cv_groups[g]["hi"]
      if x<float(lo[0])-margin || x>float(hi[0])+margin || y<float(lo[1])-margin || y>float(hi[1])+margin ||
      z<float(lo[2])-margin || z>float(hi[2])+margin { continue }
      def f64 crush=depth*(g=="frame" ? 0.36 : g=="radiator" ? 0.65 : 1.0)
      mut f64 most=0.0
      for part in _cv_groups[g]["parts"] {
         def int n=int(part["n"])
         def ptr p=part["pos"],rest=part["rest"]
         mut bool hit=false
         mut int i=0
         while i<n {
            def f64 dx=read_f(p,3*i)-x,dy=read_f(p,3*i+1)-y,dz=read_f(p,3*i+2)-z
            def f64 r=(dx*dx+dy*dy+dz*dz)*inv
            if r<1.0 {
               ;; Continuous ridges in rest space keep seams together.
               def f64 u=read_f(rest,3*i),v=read_f(rest,3*i+1),w=read_f(rest,3*i+2)
               def f64 fold=sin(21.0*u+31.0*v+16.0*w+1.4*sin(9.0*w-7.0*u))
               def f64 give=crush*(1.0-r)*(1.0-r)*(0.98+0.22*fold+0.08*sin(48.0*v-27.0*w))
               mut f64 mx=read_f(p,3*i)+nx*give-read_f(rest,3*i),my=read_f(p,3*i+1)+ny*give-read_f(rest,3*i+1),mz=read_f(p,3*i+2)+nz*give-read_f(rest,3*i+2)
               ;; Steel only folds so far.
               def f64 far=sqrt(mx*mx+my*my+mz*mz)
               if far>0.38 { def f64 k=0.38/far mx*=k my*=k mz*=k }
               write_f(p,3*i,read_f(rest,3*i)+mx) write_f(p,3*i+1,read_f(rest,3*i+1)+my) write_f(p,3*i+2,read_f(rest,3*i+2)+mz)
               def f64 ax=u+mx-x-dx,ay=v+my-y-dy,az=w+mz-z-dz
               most=high(most,sqrt(ax*ax+ay*ay+az*az))
               hit=true
            }
            i+=1
         }
         if hit { part["deformation"]=0 shape.normals(part) _upload(part) _cv_groups[g]["bent"]=true }
      }
      if most>0.004 {
         mut int at=0
         while at<moved.len && float(moved[at][1])>most { at+=1 }
         mut list next=[]
         for i in range(moved.len) { if i==at { next=next.append([g,most]) } next=next.append(moved[i]) }
         if at==moved.len { next=next.append([g,most]) }
         moved=next
      }
   }
   moved
}

fn pane_state(str g) f64 { "0 whole, up to 1 cracked, 2 gone." float(_cv_groups[g]["broken"]) }

fn _pane_at(str g,f64 x,f64 y,f64 z) list {
   ;; The pane coordinates nearest a point of the car, and how far it is.
   mut f64 best=1e9,bu=0.5,bv=0.5
   for i in range(13) { for k in range(9) {
         def f64 u=float(i)/12.0,w=float(k)/8.0
         def p=shape.screen(g,u,w)
         def f64 dx=float(p[0])-x,dy=float(p[1])-y,dz=float(p[2])-z,d=dx*dx+dy*dy+dz*dz
         if d<best { best=d bu=u bv=w }
      } }
   return [bu,bv,sqrt(best)]
}

fn _segment(int g,list a,list b) {
   if _cv_lined>=CRACKS { return }
   def int o=7*_cv_lined
   for k in range(3) { write_f(_cv_lines,o+k,float(a[k])) write_f(_cv_lines,o+3+k,float(b[k])) }
   write_f(_cv_lines,o+6,float(g))
   _cv_lined+=1
}

fn _pane_index(str g) int { def all=PANES() for i in range(all.len) { if all[i]==g { return i } } -1 }

fn crack(str g,f64 x,f64 y,f64 z,f64 harm,int seed) bool {
   "Star a pane where it was struck. True when that was too much for it."
   if !_cv_groups.contains(g) || pane_state(g)>=2.0 { return false }
   def group=_cv_groups[g]
   group["broken"]=float(group["broken"])+harm
   ;; Side and rear glass is tempered: it bursts whole. The windscreen is
   ;; laminated: it stars, and holds until it has taken a good deal.
   if float(group["broken"])>=(g=="glass_front" ? 1.0 : 0.30) { return true }
   def at=_pane_at(g,x,y,z)
   def f64 u0=float(at[0]),v0=float(at[1])
   def int id=_pane_index(g),spokes=11
   def f64 size=0.16+0.50*harm,wide=0.66
   mut list rings=[]
   for i in range(spokes) {
      def f64 a=6.2831853*(float(i)+0.8*_hash(seed+i))/float(spokes)
      def f64 len=size*(0.55+0.9*_hash(seed+31*i+7))
      mut list row=[]
      mut list last=shape.screen(g,u0,v0)
      for s in range(1,7) {
         def f64 r=len*float(s)/6.0,bend=a+0.10*(_hash(seed+i*17+s)-0.5)
         def f64 u=low(1.0,high(0.0,u0+r*cos(bend)/(wide*1.9))),w=low(1.0,high(0.0,v0+r*sin(bend)/(wide*1.1)))
         def p=shape.screen(g,u,w)
         _segment(id,last,p)
         last=p
         row=row.append(p)
      }
      rings=rings.append(row)
   }
   for s in [0,1,3] {
      for i in range(spokes) { if _hash(seed+s*101+i)>0.18 { _segment(id,rings[i][s],rings[(i+1)%spokes][s]) } }
   }
   false
}

fn _split(list whole,f64 size,int start) list {
   ;; Across the longest side, never quite in the middle, until small enough.
   mut list out=[],work=[[whole,start,0]]
   mut int at=0
   while at<work.len && out.len<120 {
      def job=work[at]
      at+=1
      def list tri=job[0]
      def int seed=int(job[1]),depth=int(job[2])
      mut int side=0
      mut f64 most=0.0
      for i in range(3) {
         def list a=tri[i]
         def list b=tri[(i+1)%3]
         def f64 x=float(a[0])-float(b[0]),y=float(a[1])-float(b[1]),z=float(a[2])-float(b[2]),d=x*x+y*y+z*z
         if d>most { most=d side=i }
      }
      if depth>=9 || most<size*size*(0.45+1.1*_hash(seed)) { out=out.append(tri) continue }
      def list a=tri[side]
      def list b=tri[(side+1)%3]
      def list c=tri[(side+2)%3]
      def f64 t=0.34+0.32*_hash(seed*7+3)
      def m=[float(a[0])+t*(float(b[0])-float(a[0])),float(a[1])+t*(float(b[1])-float(a[1])),float(a[2])+t*(float(b[2])-float(a[2]))]
      work=work.append([[a,m,c],seed*3+1,depth+1])
      work=work.append([[m,b,c],seed*5+2,depth+1])
   }
   return out
}

fn _break_up(str g,list speed,f64 floor) {
   ;; Most of the pane flies, some of its edge stays in the frame.
   if !_cv_shards {
      _cv_shards=f64buf_new(SHARDS*SHARD) _cv_teeth=f64buf_new(TEETH*10)
      for i in range(SHARDS*SHARD) { write_f(_cv_shards,i,0.0) }
      for i in range(SHARDS) { write_f(_cv_shards,i*SHARD+11,99.0) }
   }
   def int id=_pane_index(g)
   def c=centre(g),h=half(g)
   def f64 out=float(c[0])>0.3 ? 1.0 : (float(c[0])< -0.3 ? -1.0 : 0.0),size=high(0.075,0.095*sqrt(sqrt((float(h[0])+float(h[2]))*float(h[1])*6.0)))
   for part in _cv_groups[g]["parts"] {
      def ptr p=part["pos"],idx=part["idx"]
      for t in range(int(part["tris"])) {
         mut list tri=[]
         for k in range(3) { def int n=3*int(load32(idx,12*t+4*k)) tri=tri.append([read_f(p,n),read_f(p,n+1),read_f(p,n+2)]) }
         def list bits=_split(tri,size,t*97+id*13+5)
         for b in range(bits.len) {
            def list s=bits[b]
            def f64 x=(float(s[0][0])+float(s[1][0])+float(s[2][0]))/3.0,y=(float(s[0][1])+float(s[1][1])+float(s[2][1]))/3.0,z=(float(s[0][2])+float(s[1][2])+float(s[2][2]))/3.0
            def int seed=t*31+b*7+id*101
            ;; How near the edge of the pane, seen along its thin side.
            def f64 ex=abs(x-float(c[0]))/(float(h[0])+0.001),ey=abs(y-float(c[1]))/(float(h[1])+0.001),ez=abs(z-float(c[2]))/(float(h[2])+0.001)
            def f64 rim=high(ey,out!=0.0 ? ez : ex)
            if rim>0.80 && _hash(seed+11)<0.55 && _cv_toothed<TEETH {
               def int o=10*_cv_toothed
               write_f(_cv_teeth,o,float(id))
               for k in range(3) { for j in range(3) { write_f(_cv_teeth,o+1+3*k+j,float(s[k][j])) } }
               _cv_toothed+=1
               continue
            }
            def int o=SHARD*(_cv_flown%SHARDS)
            _cv_flown+=1
            def w=point_out(x,y,z)
            def f64 push=0.7+1.9*_hash(seed+1)
            for k in range(3) {
               write_f(_cv_shards,o+k,float(w[k]))
               write_f(_cv_shards,o+3+k,float(speed[k])*(0.72+0.30*_hash(seed+2))+float(_cv_base[2+k])*out*push+float(_cv_base[10+k])*(out==0.0 ? (z>0.0 ? push : -push) : 0.0)+1.5*(_hash(seed+20+k)-0.5)+(k==1 ? 0.6+0.9*_hash(seed+3) : 0.0))
               write_f(_cv_shards,o+6+k,_hash(seed+40+k)-0.5)
               def f64 ax=float(s[0][0])-x,ay=float(s[0][1])-y,az=float(s[0][2])-z,bx=float(s[1][0])-x,by=float(s[1][1])-y,bz=float(s[1][2])-z
               write_f(_cv_shards,o+12+k,float(_cv_base[2+k])*ax+float(_cv_base[6+k])*ay+float(_cv_base[10+k])*az)
               write_f(_cv_shards,o+15+k,float(_cv_base[2+k])*bx+float(_cv_base[6+k])*by+float(_cv_base[10+k])*bz)
            }
            def f64 l=1.0/sqrt(read_f(_cv_shards,o+6)*read_f(_cv_shards,o+6)+read_f(_cv_shards,o+7)*read_f(_cv_shards,o+7)+read_f(_cv_shards,o+8)*read_f(_cv_shards,o+8)+1e-6)
            for k in range(3) { write_f(_cv_shards,o+6+k,read_f(_cv_shards,o+6+k)*l) }
            write_f(_cv_shards,o+9,6.0+14.0*_hash(seed+5)) write_f(_cv_shards,o+10,0.0) write_f(_cv_shards,o+11,2.5*_hash(seed+6)) write_f(_cv_shards,o+18,floor)
         }
      }
   }
}

fn glass_step(f64 dt) {
   "Move the flying glass: it falls, skips once or twice and lies on the road."
   if !_cv_shards { return }
   for i in range(SHARDS) {
      def int o=SHARD*i
      def f64 age=read_f(_cv_shards,o+11)
      if age>14.0 { continue }
      write_f(_cv_shards,o+11,age+dt)
      if read_f(_cv_shards,o+9)==0.0 { continue }
      write_f(_cv_shards,o+4,read_f(_cv_shards,o+4)-9.81*dt)
      for k in range(3) { write_f(_cv_shards,o+k,read_f(_cv_shards,o+k)+read_f(_cv_shards,o+3+k)*dt) write_f(_cv_shards,o+3+k,read_f(_cv_shards,o+3+k)*(1.0-0.5*dt)) }
      write_f(_cv_shards,o+10,read_f(_cv_shards,o+10)+read_f(_cv_shards,o+9)*dt)
      def f64 road=read_f(_cv_shards,o+18)+0.012
      if read_f(_cv_shards,o+1)<road && read_f(_cv_shards,o+4)<0.0 {
         write_f(_cv_shards,o+1,road)
         def f64 hit= -read_f(_cv_shards,o+4)
         if hit>0.9 {
            write_f(_cv_shards,o+4,0.26*hit) write_f(_cv_shards,o+3,0.62*read_f(_cv_shards,o+3)) write_f(_cv_shards,o+5,0.62*read_f(_cv_shards,o+5)) write_f(_cv_shards,o+9,0.7*read_f(_cv_shards,o+9))
         } else {
            ;; Down flat for good.
            write_f(_cv_shards,o+9,0.0) write_f(_cv_shards,o+10,0.0)
            for k in range(3) { write_f(_cv_shards,o+3+k,0.0) }
            def f64 la=sqrt(read_f(_cv_shards,o+12)*read_f(_cv_shards,o+12)+read_f(_cv_shards,o+13)*read_f(_cv_shards,o+13)+read_f(_cv_shards,o+14)*read_f(_cv_shards,o+14)),lb=sqrt(read_f(_cv_shards,o+15)*read_f(_cv_shards,o+15)+read_f(_cv_shards,o+16)*read_f(_cv_shards,o+16)+read_f(_cv_shards,o+17)*read_f(_cv_shards,o+17)),a=float(i)*2.4
            write_f(_cv_shards,o+12,la*cos(a)) write_f(_cv_shards,o+13,0.0) write_f(_cv_shards,o+14,la*sin(a))
            write_f(_cv_shards,o+15,lb*cos(a+2.2)) write_f(_cv_shards,o+16,0.0) write_f(_cv_shards,o+17,lb*sin(a+2.2))
         }
      }
   }
}

;; Loose glass and what is left in the frames. Returns the vertices used.
fn _draw_shards(int from,list eye) int {
   mut int n=from
   if !_cv_shards { return n }
   for i in range(_cv_toothed) {
      if n+3>GLASS_VERTS { break }
      def int o=10*i,id=int(read_f(_cv_teeth,o))
      def str g=PANES()[id]
      def str door=g=="glass_door_l" ? "door_l" : (g=="glass_door_r" ? "door_r" : "")
      if bool(_cv_groups[g]["hide"]) || (door!="" && _cv_groups.contains(door) && (bool(_cv_groups[door]["off"]) || _cv_groups[door]["swing"].len>0 && abs(float(_cv_groups[door]["swing"][1]))>0.02)) { continue }
      def f64 lit=0.55+0.35*_hash(i*13+1)
      for k in range(3) { _seen(n+k,read_f(_cv_teeth,o+1+3*k),read_f(_cv_teeth,o+2+3*k),read_f(_cv_teeth,o+3+3*k),_pack(0.80*lit,0.95*lit,0.98*lit,0.50)) }
      n+=3
   }
   for i in range(SHARDS) {
      def int o=SHARD*i
      def f64 age=read_f(_cv_shards,o+11)
      if age>14.0 || n+3>GLASS_VERTS { continue }
      def f64 x=read_f(_cv_shards,o),y=read_f(_cv_shards,o+1),z=read_f(_cv_shards,o+2),kx=read_f(_cv_shards,o+6),ky=read_f(_cv_shards,o+7),kz=read_f(_cv_shards,o+8)
      def f64 c=cos(read_f(_cv_shards,o+10)),s=sin(read_f(_cv_shards,o+10))
      mut list r=[]
      for j in [12,15] {
         def f64 ax=read_f(_cv_shards,o+int(j)),ay=read_f(_cv_shards,o+int(j)+1),az=read_f(_cv_shards,o+int(j)+2),d=(kx*ax+ky*ay+kz*az)*(1.0-c)
         r=r.append(ax*c+(ky*az-kz*ay)*s+kx*d) r=r.append(ay*c+(kz*ax-kx*az)*s+ky*d) r=r.append(az*c+(kx*ay-ky*ax)*s+kz*d)
      }
      def f64 ax=float(r[0]),ay=float(r[1]),az=float(r[2]),bx=float(r[3]),by=float(r[4]),bz=float(r[5])
      ;; It flashes as it turns through the light.
      def f64 nx=ay*bz-az*by,ny=az*bx-ax*bz,nz=ax*by-ay*bx,l=1.0/sqrt(nx*nx+ny*ny+nz*nz+1e-18)
      def f64 shine=abs((nx*0.42+ny*0.80+nz*0.42)*l),f=shine*shine,flash=f*f*f
      def f64 fade=low(1.0,(14.0-age)*0.4)
      def int tint=_pack(low(1.0,0.34+0.75*flash),low(1.0,0.44+0.70*flash),low(1.0,0.47+0.68*flash),fade*low(0.95,0.36+0.6*flash))
      _vertex(n,x+ax,y+ay,z+az,tint) _vertex(n+1,x+bx,y+by,z+bz,tint) _vertex(n+2,x-ax-bx,y-ay-by,z-az-bz,tint)
      n+=3
   }
   return n
}

fn shatter(str g,list speed,f64 floor) list {
   "Break a pane into flying pieces. speed: the car's there; floor: height of the road. Returns places on it for a little glass dust."
   _break_up(g,speed,floor)
   def group=_cv_groups[g]
   group["broken"]=2.0
   mut list keep=[]
   for h in _cv_holes { if h[0]!=g { keep=keep.append(h) } }
   _cv_holes=keep

   def int id=_pane_index(g)
   mut int i=0
   while i<_cv_lined { if int(read_f(_cv_lines,7*i+6))==id { _cv_lined-=1 memcpy(_cv_lines+56*i,_cv_lines+56*_cv_lined,56) } else { i+=1 } }
   mut list out=[]
   for u in [0.12,0.37,0.62,0.87] { for v in [0.2,0.5,0.8] { def p=shape.screen(g,float(u),float(v)) out=out.append(point_out(float(p[0]),float(p[1]),float(p[2]))) } }
   out
}

fn puncture(str g,f64 x,f64 y,f64 z,f64 nx,f64 ny,f64 nz) {
   "A round's hole, kept on the piece it went through."
   if _cv_holes.len>=64 { mut list keep=[] for i in range(1,_cv_holes.len) { keep=keep.append(_cv_holes[i]) } _cv_holes=keep }
   _cv_holes=_cv_holes.append([g,x,y,z,nx,ny,nz])
}

;; Keep one immutable vertex buffer per revision of a damaged part. Sound
;; panels cost no vertex copies and successive checkpoints share the dents.
fn checkpoint() dict {
   def groups={}
   for g in _cv_groups.keys() {
      def row=_cv_groups[g]
      if row["off"] || row["bent"] || float(row["broken"])>0.0 || row["swing"].len>0 {
         groups[g]=[row["off"],row["broken"],row["swing"],row["at"]]
      }
   }
   def dents={}
   for i in range(_cv_parts.len) {
      def part=_cv_parts[i]
      if !_cv_groups[part["group"]]["bent"] { continue }
      if !part.get("deformation",0) {
         def int size=24*int(part["n"])
         def bytes data=bytes(size)
         memcpy(data,part["pos"],size)
         part["deformation"]=data
      }
      dents[i]=part["deformation"]
   }
   def bytes cracks=bytes(56*_cv_lined)
   if _cv_lined>0 { memcpy(cracks,_cv_lines,56*_cv_lined) }
   {"groups":groups,"dents":dents,"holes":_cv_holes,"rolling":_cv_rolling,"soot":_cv_soot,"lines":cracks,"n":_cv_lined}
}

fn restore(dict saved) {
   def dents=saved["dents"]
   for i in range(_cv_parts.len) {
      def part=_cv_parts[i],group=_cv_groups[part["group"]]
      if !group["bent"] && !dents.contains(i) { continue }
      def int size=24*int(part["n"])
      def ptr src=dents.get(i,part["rest"])
      if memcmp(part["pos"],src,size)!=0 {
         memcpy(part["pos"],src,size) shape.normals(part) _upload(part)
      }
      part["deformation"]=dents.get(i,0)
   }
   for g in _cv_groups.keys() {
      def group=_cv_groups[g],row=saved["groups"].get(g,[false,0.0,[],[]])
      group["off"]=row[0] group["broken"]=row[1] group["swing"]=row[2] group["at"]=row[3] group["bent"]=false
   }
   for i in dents.keys() { _cv_groups[_cv_parts[i]["group"]]["bent"]=true }
   _cv_holes=saved["holes"] _cv_rolling=saved["rolling"]
   if _cv_soot!=float(saved["soot"]) { char(float(saved["soot"])) }
   _cv_lined=int(saved["n"])
   if _cv_lined>0 { memcpy(_cv_lines,saved["lines"],56*_cv_lined) }
   _cv_toothed=0
   if _cv_shards { for i in range(SHARDS) { write_f(_cv_shards,i*SHARD+11,99.0) } }
}

fn mend() {
   "Good as new."
   for part in _cv_parts {
      def int n=int(part["n"])
      def ptr p=part["pos"],rest=part["rest"]
      mut bool bent=false
      mut int i=0
      while i<3*n && !bent { if read_f(p,i)!=read_f(rest,i) { bent=true } i+=1 }
      if bent { part["deformation"]=0 memcpy(p,rest,24*n) shape.normals(part) _upload(part) }
   }
   _cv_rolling=[[],[],[],[]]
   if _cv_soot>0.0 { char(0.0) }
   for g in _cv_groups.keys() { def group=_cv_groups[g] group["bent"]=false group["off"]=false group["broken"]=0.0 group["swing"]=[] group["at"]=[] }
   _cv_lined=0 _cv_holes=[] _cv_toothed=0
   if _cv_shards { for i in range(SHARDS) { write_f(_cv_shards,i*SHARD+11,99.0) } }
}

;; ---- Rounds --------------------------------------------------------------------------
fn _solid(str g,dict group) bool {
   if bool(group["off"]) || bool(group["hide"]) || float(group["broken"])>=2.0 { return false }
   if g=="glass_door_l" && _cv_groups.contains("door_l") && hidden("door_l") { return false }
   if g=="glass_door_r" && _cv_groups.contains("door_r") && hidden("door_r") { return false }
   !_moving(g) && g!="cabin" && g!="wipers"
}

fn _facing(ptr p,ptr idx,int t,f64 ox,f64 oy,f64 oz,f64 dx,f64 dy,f64 dz) list {
   ;; Unit normal of a face, turned against the ray.
   def int a=3*int(load32(idx,12*t)),b=3*int(load32(idx,12*t+4)),c=3*int(load32(idx,12*t+8))
   def f64 ux=read_f(p,b)-read_f(p,a),uy=read_f(p,b+1)-read_f(p,a+1),uz=read_f(p,b+2)-read_f(p,a+2)
   def f64 vx=read_f(p,c)-read_f(p,a),vy=read_f(p,c+1)-read_f(p,a+1),vz=read_f(p,c+2)-read_f(p,a+2)
   def f64 x=uy*vz-uz*vy,y=uz*vx-ux*vz,z=ux*vy-uy*vx
   def f64 l=(x*dx+y*dy+z*dz>0.0 ? -1.0 : 1.0)/sqrt(x*x+y*y+z*z+1e-30)
   [x*l,y*l,z*l]
}

fn _first(ptr p,ptr idx,int tris,f64 ox,f64 oy,f64 oz,f64 dx,f64 dy,f64 dz,f64 limit,ptr out) int {
   ;; Nearest face of a part along a ray, or -1. The distance goes to out.
   mut int i=0,best= -1
   mut f64 near=limit
   while i<tris {
      def int a=3*int(load32(idx,12*i)),b=3*int(load32(idx,12*i+4)),c=3*int(load32(idx,12*i+8))
      def f64 ax=read_f(p,a),ay=read_f(p,a+1),az=read_f(p,a+2)
      def f64 ux=read_f(p,b)-ax,uy=read_f(p,b+1)-ay,uz=read_f(p,b+2)-az
      def f64 vx=read_f(p,c)-ax,vy=read_f(p,c+1)-ay,vz=read_f(p,c+2)-az
      def f64 hx=dy*vz-dz*vy,hy=dz*vx-dx*vz,hz=dx*vy-dy*vx,det=ux*hx+uy*hy+uz*hz
      if det>1e-12 || det< -1e-12 {
         def f64 inv=1.0/det,sx=ox-ax,sy=oy-ay,sz=oz-az,u=(sx*hx+sy*hy+sz*hz)*inv
         if u>= -1e-6 && u<=1.000001 {
            def f64 qx=sy*uz-sz*uy,qy=sz*ux-sx*uz,qz=sx*uy-sy*ux,v=(dx*qx+dy*qy+dz*qz)*inv
            if v>= -1e-6 && u+v<=1.000001 {
               def f64 t=(vx*qx+vy*qy+vz*qz)*inv
               if t>0.0 && t<near { near=t best=i }
            }
         }
      }
      i+=1
   }
   if best>=0 { write_f(out,0,near) }
   best
}

fn _reaches(list lo,list hi,f64 pad,list o,list d,f64 limit) bool {
   mut f64 t0=0.0,t1=limit
   for k in range(3) {
      def f64 a=float(lo[k])-pad-float(o[k]),b=float(hi[k])+pad-float(o[k]),go=float(d[k])
      if abs(go)<1e-9 { if a>0.0 || b<0.0 { return false } continue }
      def f64 p=a/go,q=b/go
      t0=high(t0,low(p,q)) t1=low(t1,high(p,q))
   }
   t0<=t1
}

fn local_ray(list start,list dir,f64 limit,bool panes=true) list {
   "First piece a line in the car's own frame meets: [distance, group, normal], or []. panes: glass counts."
   mut list best=[]
   mut f64 near=limit
   def ptr out=malloc(8)
   if !out { return [] }
   defer { free(out) }
   for g in _cv_groups.keys() {
      def group=_cv_groups[g]
      if !_solid(g,group) || (!panes && _cv_glass(g)) { continue }
      ;; A swung door is hit where it is: bring the line to its rest place.
      def str hinge=g=="glass_door_l" ? "door_l" : (g=="glass_door_r" ? "door_r" : g)
      def list turn=_cv_groups[_cv_groups.contains(hinge) ? hinge : g]["swing"]
      mut list o=start,d=dir
      if turn.len==3 {
         def list pivot=turn[2]
         _axis_turn(_cv_local,int(turn[0]),float(turn[1]),float(pivot[0]),float(pivot[1]),float(pivot[2]))
         o=[] d=[]
         for k in range(3) {
            def int c=2+4*k
            mut f64 a=0.0,b=0.0
            for j in range(3) { a+=float(_cv_local[c+j])*(float(start[j])-float(_cv_local[14+j])) b+=float(_cv_local[c+j])*float(dir[j]) }
            o=o.append(a) d=d.append(b)
         }
      }
      if !_reaches(group["lo"],group["hi"],group.get("bent",false) ? 0.40 : 0.01,o,d,near) { continue }
      def f64 ox=float(o[0]),oy=float(o[1]),oz=float(o[2]),dx=float(d[0]),dy=float(d[1]),dz=float(d[2])
      for part in group["parts"] {
         def ptr p=part["pos"],idx=part["idx"]
         def int t=_first(p,idx,int(part["tris"]),ox,oy,oz,dx,dy,dz,near,out)
         if t<0 { continue }
         near=read_f(out,0)
         mut n=_facing(p,idx,t,ox,oy,oz,dx,dy,dz)
         if turn.len==3 {
            mut list w=[]
            for j in range(3) { w=w.append(float(_cv_local[2+j])*float(n[0])+float(_cv_local[6+j])*float(n[1])+float(_cv_local[10+j])*float(n[2])) }
            n=w
         }
         best=[near,g,n]
      }
   }
   best
}

;; Both picking and drawing use the interpolated strut and steering
;; angles, including toe and camber changes as the suspension compresses.
fn _camber(ptr v,int w,f64 side) f64 {
   side*(-0.020-0.16*(read_f(v,spec.REST_LEN)-read_f(v,w+27)))+read_f(v,w+19)
}

fn _steer_angle(ptr v,int w,f64 side) f64 {
   read_f(v,w+43)+side*0.045*(read_f(v,spec.REST_LEN)-read_f(v,w+27))
}

fn ray(ptr v,list start,list dir,f64 limit) list {
   "First wheel a line in the car's own frame meets: [distance, wheel, radius it struck at], or []."
   mut list best=[]
   mut f64 near=limit
   for i in range(4) {
      def int w=car.wheel(i)
      if read_f(v,w+26)>0.5 || (_covered==8 && i%2==1) { continue }
      def f64 side=i%2==0 ? 1.0 : -1.0
      def f64 cx=_covered==8 ? 0.0 : side*(i<2 ? read_f(v,spec.TRACK_F) : read_f(v,spec.TRACK_R)),cy=car.mount(v)-read_f(v,w+27),cz=i<2 ? read_f(v,spec.BASE_F) : read_f(v,spec.BASE_R)
      ;; In the wheel's frame the tyre is a drum along x.
      def f64 turn=_covered==8 ? read_f(v,w+43) : _steer_angle(v,w,side),tilt=_covered==8 ? 0.0 : _camber(v,w,side)
      def f64 c=cos(turn),s=sin(turn),ct=cos(tilt),st=sin(tilt),r=car.radius(v,i)
      def f64 width=0.5*read_f(v,spec.WHEEL_W)*(read_f(v,w+28)>0.5 ? 0.166/0.137 : 1.0)
      def f64 ox=float(start[0])-cx,oy=float(start[1])-cy,oz=float(start[2])-cz
      def f64 u=ox*c-oz*s,du=float(dir[0])*c-float(dir[2])*s
      def f64 px=u*ct-oy*st,py=u*st+oy*ct,pz=ox*s+oz*c
      def f64 dx=du*ct-float(dir[1])*st,dy=du*st+float(dir[1])*ct,dz=float(dir[0])*s+float(dir[2])*c
      ;; Its two faces, then its tread.
      for f in [width,-width] {
         if abs(dx)<1e-6 { continue }
         def f64 t=(float(f)-px)/dx
         if t<=0.0 || t>=near { continue }
         def f64 y=py+dy*t,z=pz+dz*t,q=sqrt(y*y+z*z)
         if q<r { near=t best=[t,i,q] }
      }
      def f64 a=dy*dy+dz*dz,b=py*dy+pz*dz,k=py*py+pz*pz-r*r,disc=b*b-a*k
      if a>1e-9 && disc>0.0 {
         def f64 t=(-b-sqrt(disc))/a
         if t>0.0 && t<near && abs(px+dx*t)<width { near=t best=[t,i,r] }
      }
   }
   best
}

;; ---- Drawing --------------------------------------------------------------------------
fn _bake_part(dict part,list m) {
   ;; Count first. An extra wheel or trim piece must not silently disappear
   ;; when a paint or rubber batch crosses a fixed triangle budget.
   def int finish=part["finish"]
   def str name=to_str(finish)
   if !_cv_pile.contains(name) { _cv_pile[name]=[[],0,finish,0] }
   def pile=_cv_pile[name]
   pile[0]=pile[0].append([part,slice(m,0,m.len)])
   pile[1]+=int(part["n"])
   pile[3]+=3*int(part["tris"])
}

fn _bake_vertices(dict part,list m,ptr verts,ptr indices,int start,int first) {
   ;; Preserve welds and transform each vertex once, including hard edges.
   def int finish=part["finish"],n=part["n"],count=3*int(part["tris"])
   def ptr p=part["pos"],q=part["nor"],idx=part["idx"],c=part["col"]
   def f64 a0=float(m[2]),a1=float(m[3]),a2=float(m[4]),b0=float(m[6]),b1=float(m[7]),b2=float(m[8]),c0=float(m[10]),c1=float(m[11]),c2=float(m[12])
   def f64 px=float(m[14]),py=float(m[15]),pz=float(m[16])
   ;; Cofactors give the inverse-transpose normal up to a common scale,
   ;; including non-uniform wheel widths, camber and compressed struts.
   def f64 ax=b1*c2-b2*c1,ay=b2*c0-b0*c2,az=b0*c1-b1*c0
   def f64 bx=c1*a2-c2*a1,by=c2*a0-c0*a2,bz=c0*a1-c1*a0
   def f64 cx=a1*b2-a2*b1,cy=a2*b0-a0*b2,cz=a0*b1-a1*b0
   mut int k=0
   while k<n {
      mut int ink=int(load32(c,4*k))&0xffffffff
      if finish==shape.GLASS {
         def f64 sky=low(1.0,high(0.0,(read_f(p,3*k+1)-0.25)*1.6))
         ink=_pack(0.40+0.20*sky,0.54+0.17*sky,0.61+0.16*sky,0.105+0.065*sky)
      }
      def f64 x=read_f(p,3*k),y=read_f(p,3*k+1),z=read_f(p,3*k+2),nx=read_f(q,3*k),ny=read_f(q,3*k+1),nz=read_f(q,3*k+2)
      def f64 u=ax*nx+bx*ny+cx*nz,v=ay*nx+by*ny+cy*nz,w=az*nx+bz*ny+cz*nz,l=1.0/sqrt(u*u+v*v+w*w+1e-18)
      store_vertex64_typed(verts,start+k,a0*x+b0*y+c0*z+px,a1*x+b1*y+c1*z+py,a2*x+b2*y+c2*z+pz,0.0,0.0,ink,-1,u*l,v*l,w*l)
      k+=1
   }
   k=0
   while k<count { store32(indices,start+load32(idx,4*k),4*(first+k)) k+=1 }
}

fn _parked_mesh(ptr verts,int n,ptr idx,int count,int finish) any {
   if finish==shape.GLASS {
      ;; The alpha pass consumes triangles. Expand once when baking or
      ;; restoring the parking row, before the indexed blob is released.
      def ptr glass=malloc(count*gfx.VERTEX_STRIDE)
      if !glass { return 0 }
      for i in range(count) {
         def int k=load32(idx,i*4)
         if k<0 || k>=n { free(glass) return 0 }
         memcpy(glass+i*gfx.VERTEX_STRIDE,verts+k*gfx.VERTEX_STRIDE,gfx.VERTEX_STRIDE)
      }
      return {"window_vertices":glass,"count":count}
   }
   def int look=_surface(finish)
   def mesh=gfx.mesh_create_indexed(verts,n,idx,count,{"storage":"static","index_type_u32":true,"vc_mode":1})
   if !is_dict(mesh) { return 0 }
   mesh["ptr"]=0 mesh["idx_ptr"]=0
   mesh["tex_id"]= -1 mesh["vc_mode"]=1 mesh["base_color_u32"]=0xffffffff mesh["material_u32"]=look
   mesh["material_slab"]=render_utils.pack_material_slab({"base_color_u32":0xffffffff,"material_u32":look,"tex_id":-1})
   mesh
}

fn _restore_parked(ptr blob) list {
   mut list out=[]
   mut int at=16
   def int size=load32(blob,8)
   while at<size {
      def int finish=load32(blob,at),n=load32(blob,at+4),count=load32(blob,at+8)
      def ptr verts=blob+at+16,idx=verts+n*gfx.VERTEX_STRIDE
      def mesh=_parked_mesh(verts,n,idx,count,finish)
      if !is_dict(mesh) { release_baked(out) return [] }
      out=out.append(mesh)
      at+=16+n*gfx.VERTEX_STRIDE+count*4
   }
   out
}

fn bake(ptr v,int shell,int wheels,int bay= -1) list {
   "The car of a preset at rest as a few still meshes in its own frame. Call it before prepare: it borrows the live parts."
   if ready() { return [] }
   def list entry=parked.slot(v,shell,wheels,bay,gfx.VERTEX_STRIDE)
   def ptr hit=parked.load(entry,gfx.VERTEX_STRIDE)
   if hit {
      def list cached=_restore_parked(hit)
      free(hit)
      if cached.len>0 { return cached }
   }
   _cv_baking=true _cv_pile={}
   def int keep=_cv_style
   style(wheels)
   prepare(shell)
   _cv_base=matrix.mat4_identity()
   draw(v,matrix.mat4_identity(),[0.0,0.0,0.0,0.0,0.0,0.0],false)
   mut list out=[]
   mut int total=16,at=16
   if entry.len==2 {
      for pile in _cv_pile.values() { total+=16+int(pile[1])*gfx.VERTEX_STRIDE+4*int(pile[3]) }
   }
   def ptr blob=total>16 && total<=parked.LIMIT ? malloc(total) : 0
   for name in _cv_pile.keys() {
      def pile=_cv_pile[name]
      def int n=int(pile[1]),finish=int(pile[2]),count=int(pile[3])
      if n>0 && count>0 {
         def int size=n*gfx.VERTEX_STRIDE+4*count
         def ptr verts=blob ? blob+at+16 : malloc(size)
         if !verts { continue }
         def ptr idx=verts+n*gfx.VERTEX_STRIDE
         if blob {
            store32(blob,finish,at) store32(blob,n,at+4) store32(blob,count,at+8) store32(blob,0,at+12)
            at+=16+size
         }
         mut int start=0,first=0
         for entry in pile[0] {
            def piece=entry[0]
            _bake_vertices(piece,entry[1],verts,idx,start,first)
            start+=int(piece["n"]) first+=3*int(piece["tris"])
         }
         def mesh=_parked_mesh(verts,n,idx,count,finish)
         if !blob { free(verts) }
         if is_dict(mesh) { out=out.append(mesh) }
      }
   }
   if blob {
      if at==total && out.len==_cv_pile.len { parked.save(entry,blob,total) }
      free(blob)
   }
   _cv_pile={}
   release()
   _cv_baking=false style(keep)
   out
}

fn draw_baked(list meshes,list at,bool shadow=false) {
   gfx.set_unlit(false)
   gfx.set_model_matrix(at)
   for m in meshes { if !m.contains("window_vertices") { _=gfx.draw_mesh(m) } }
   if !shadow {
      for m in meshes {
         if m.contains("window_vertices") { _=gfx.draw_effect_vertices(m["window_vertices"],int(m["count"]),false) }
      }
   }
   gfx.set_unlit(true)
}

fn release_baked(list meshes) {
   for m in meshes {
      if m.contains("window_vertices") { free(m["window_vertices"]) continue }
      def ptr p=m.get("material_slab",0)
      m["material_slab"]=0 _=gfx.mesh_destroy(m)
      if p { free(p) }
   }
}

fn _mesh(dict part,list m,bool glow,bool low_=false) {
   if _cv_baking { _bake_part(part,m) return }
   def mesh=part.get("mesh",0)
   if !is_dict(mesh) { return }
   gfx.set_model_matrix(m)
   mesh["material_slab"]=_cv_soot>0.0 && part.get("ash",0) ? part["ash"] : glow && part["glow"] ? part["glow"] : (low_ && part["dim"] ? part["dim"] : part["slab"])
   _=gfx.draw_mesh(mesh)
}

fn _group(str g,list m) {
   if !_cv_groups.contains(g) { return }
   def group=_cv_groups[g]
   for part in group["parts"] { _mesh(part,m,bool(group["lit"]),bool(group.get("low",false))) }
}

fn _wheel(ptr v,int i,list world) {
   def int w=car.wheel(i)
   def bool right=i%2==1
   def f64 side=right ? -1.0 : 1.0
   def f64 cx=side*(i<2 ? read_f(v,spec.TRACK_F) : read_f(v,spec.TRACK_R)),cz=i<2 ? read_f(v,spec.BASE_F) : read_f(v,spec.BASE_R),len=read_f(v,w+27)
   def f64 cy=car.mount(v)-len
   def f64 axle=cz>0.0 ? 1.0 : -1.0
   def f64 end=cx-side*read_f(v,spec.WHEEL_W)*0.43
   def f64 track_y=car.mount(v)-0.5*(len+read_f(v,car.wheel(right ? i-1 : i+1)+27))
   if !right {
      _limb(world,"diff",[0.0,track_y,cz-0.18*axle],[0.0,track_y,cz+0.18*axle])
      _limb(world,"drive",[0.0,-0.16,0.0],[0.0,track_y,cz])
   }
   if read_f(v,w+26)>0.5 { return }
   _limb(world,"drive",[0.0,track_y,cz],[end,cy,cz])
   ;; The open chassis has fixed pickup points on its cage. In a closed
   ;; wheel well the strut and the wishbone follow the preset's axle.
   if _covered==0 {
      def f64 z=axle>0.0 ? 1.14 : -1.22
      _limb(world,"shock",[side*0.46,0.34,z],[end,cy,cz])
      _limb(world,"link",[side*0.56,-0.17,axle*1.45],[end,cy-0.05,cz])
      _limb(world,"link",[side*0.46,-0.17,z],[end,cy-0.05,cz])
      _limb(world,"link",[side*0.46,0.12,z],[end,cy+0.09,cz])
      _limb(world,"link",[end,cy-0.05,cz],[end,cy+0.09,cz])
   } elif shape.cage(_covered) {
      _limb(world,"shock",[side*0.52,0.42,axle*1.48],[end,cy,cz])
      _limb(world,"link",[side*0.56,-0.17,axle*1.45],[end,cy-0.05,cz])
      _limb(world,"link",[side*0.68,-0.21,axle*0.64],[end,cy-0.05,cz])
   } else {
      _limb(world,"shock",[side*0.49,0.25,cz-0.08*axle],[end,cy,cz])
      for dz in [-0.24,0.24] { _limb(world,"link",[side*0.39,-0.12,cz+float(dz)],[end,cy-0.05,cz]) }
   }
   ;; The struts lean the wheels in a little as they compress.
   def f64 camber=_camber(v,w,side)
   _axis_turn(_cv_turn,1,_steer_angle(v,w,side),0.0,0.0,0.0)
   _cv_turn[14]=cx _cv_turn[15]=cy _cv_turn[16]=cz
   _axis_turn(_cv_local,2,-camber,0.0,0.0,0.0)
   def hub=matrix.mat4_mul(world,matrix.mat4_mul(_cv_turn,_cv_local))
   _axis_turn(_cv_local,1,right ? 3.141592653589793 : 0.0,0.0,0.0,0.0)
   def f64 width=read_f(v,spec.WHEEL_W)/0.274,radius=read_f(v,spec.WHEEL_R)/0.345
   _cv_local[2]=float(_cv_local[2])*width
   _cv_local[7]=radius _cv_local[12]=float(_cv_local[12])*radius
   def still=matrix.mat4_mul(hub,_cv_local)
   _group("hub",still)
   _axis_turn(_cv_local,0,right ? -read_f(v,w+42) : read_f(v,w+42),0.0,0.0,0.0)
   def turned=matrix.mat4_mul(still,_cv_local)
   _group("rotor",turned)
   _group(to_str(_cv_set[2]),turned)
   if read_f(v,w+28)>0.5 {
      ;; A puncture costs the same travel in metres on every preset.
      def f64 scale=car.radius(v,i)/(0.278*radius)
      for k in range(3) {
         turned[6+k]=float(turned[6+k])*scale
         turned[10+k]=float(turned[10+k])*scale
      }
      _group("tyre_flat",turned)
   } else { _group(to_str(_cv_set[3]),turned) }
}

fn draw(ptr v,list world,list controls,bool shadow) {
   "Every solid piece. controls: turn of the steering wheel, lever fore and aft, lever across, throttle, brake, clutch."
   if _cv_parts.len==0 { return }
   def f64 x=float(_cv_base[14]),y=float(_cv_base[15]),z=float(_cv_base[16])
   ;; Tested in the world, not in the space of whatever was drawn last. The
   ;; monster truck and an open door reach well past the wheels.
   if !_cv_baking { gfx.set_model_matrix(world) }
   if !_cv_baking && !gfx.world_box_visible(x,y,z,3.4,3.4,3.4,true) { _loose(world) return }
   gfx.set_unlit(false)
   def base=matrix.mat4_mul(world,_cv_base)
   for g in _cv_groups.keys() {
      def group=_cv_groups[g]
      if bool(group["hide"]) { continue }
      if bool(group["off"]) { continue }
      if _moving(g) || (_cv_glass(g) && !_cv_baking) || (shadow && g=="cabin") { continue }
      if _covered==8 && g=="stand" {
         ;; Sweep back and tuck the foot against the frame as the seat fills.
         def f64 u=1.0-car.stand(v),fold=u*u*(3.0-2.0*u)
         _axis_turn(_cv_local,2,-0.46*fold,0.128,-0.127,-0.196)
         _axis_turn(_cv_turn,0,1.72*fold,0.128,-0.127,-0.196)
         _group(g,matrix.mat4_mul(base,matrix.mat4_mul(_cv_turn,_cv_local)))
         continue
      }
      if _covered==8 && (g=="fork" || g=="lamp_head_l" || g=="moto_f" || g=="moto_r") {
         def bool front=g!="moto_r"
         def int w=car.wheel(front ? 0 : 2)
         _axis_turn(_cv_turn,1,front ? read_f(v,w+43) : 0.0,0.0,0.0,0.73)
         if g=="fork" || g=="lamp_head_l" { _group(g,matrix.mat4_mul(base,_cv_turn)) continue }
         if read_f(v,w+26)>0.5 || read_f(v,car.wheel(front ? 1 : 3)+26)>0.5 { continue }
         def f64 z=front ? 0.73 : -0.73
         _axis_turn(_cv_local,0,read_f(v,w+42),0.0,-0.175,z)
         if read_f(v,w+28)>0.5 {
            ;; Shrink about the axle so the spinning hub stays on the fork.
            def f64 scale=car.radius(v,front ? 0 : 2)/read_f(v,spec.WHEEL_R)
            for k in [7,8,11,12] { _cv_local[k]=float(_cv_local[k])*scale }
            _cv_local[15]=-0.175+0.175*float(_cv_local[7])-z*float(_cv_local[11])
            _cv_local[16]=z+0.175*float(_cv_local[8])-z*float(_cv_local[12])
         }
         _cv_local[15]=float(_cv_local[15])+car.mount(v)-read_f(v,w+27)+0.175
         _group(g,matrix.mat4_mul(base,matrix.mat4_mul(_cv_turn,_cv_local)))
         continue
      }
      def turn=group["swing"]
      if turn.len==3 {
         def p=turn[2]
         _axis_turn(_cv_local,int(turn[0]),float(turn[1]),float(p[0]),float(p[1]),float(p[2]))
         _group(g,matrix.mat4_mul(base,_cv_local))
      } else { _group(g,base) }
   }
   if _covered==8 { _loose(world) return }
   for i in range(4) { _wheel(v,i,base) }
   if !shadow {
      def dials=shape.GAUGES()
      for i in range(3) {
         def p=dials[i]
         def f64 amount=i==0 ? read_f(v,car.ENG_OMEGA)/read_f(v,spec.REDLINE) : (i==1 ? car.speed(v)/85.0 : car.boost_level(v)/high(1.0,read_f(v,spec.BOOST_PA)))
         _axis_turn(_cv_turn,0,0.10,0.0,0.0,0.0)
         _cv_turn[14]=p[0] _cv_turn[15]=p[1] _cv_turn[16]=float(p[2])-0.009
         _axis_turn(_cv_local,2,2.2-4.4*low(1.0,amount),0.0,0.0,0.0)
         if i>0 { _cv_local[6]=float(_cv_local[6])*0.74 _cv_local[7]=float(_cv_local[7])*0.74 }
         _group("needle",matrix.mat4_mul(base,matrix.mat4_mul(_cv_turn,_cv_local)))
      }
      ;; The steering wheel leans with its column and turns about it.
      def p=shape.STEER_PIVOT()
      _axis_turn(_cv_turn,0,shape.STEER_TILT,0.0,0.0,0.0)
      _cv_turn[14]=p[0] _cv_turn[15]=p[1] _cv_turn[16]=p[2]
      _axis_turn(_cv_local,2,float(controls[0]),0.0,0.0,0.0)
      _group("steer",matrix.mat4_mul(base,matrix.mat4_mul(_cv_turn,_cv_local)))
      def l=shape.LEVER_PIVOT()
      _axis_turn(_cv_turn,0,float(controls[1]),0.0,0.0,0.0)
      _cv_turn[14]=l[0] _cv_turn[15]=l[1] _cv_turn[16]=l[2]
      _axis_turn(_cv_local,2,float(controls[2]),0.0,0.0,0.0)
      _group("lever",matrix.mat4_mul(base,matrix.mat4_mul(_cv_turn,_cv_local)))
      def r=shape.PEDAL_PIVOT()
      for i in range(3) {
         _axis_turn(_cv_turn,0,-0.42*float(controls[3+i]),0.0,0.0,0.0)
         _cv_turn[14]=shape.PEDAL_X(i) _cv_turn[15]=r[1] _cv_turn[16]=r[2]
         _group(i==0 ? "pedal_0" : (i==1 ? "pedal_1" : "pedal_2"),matrix.mat4_mul(base,_cv_turn))
      }
   }
   _loose(world)
}

fn _limb(list base,str group,list a,list b) {
   def f64 x=float(b[0])-float(a[0]),y=float(b[1])-float(a[1]),z=float(b[2])-float(a[2])
   def f64 d=sqrt(x*x+y*y+z*z)+1e-8,r=sqrt(x*x+z*z)+1e-8
   def m=matrix.mat4_identity()
   m[2]=z/r m[4]= -x/r
   m[6]= -x*y/(r*d) m[7]=r/d m[8]= -z*y/(r*d)
   for i in range(3) { m[10+i]=float(b[i])-float(a[i]) m[14+i]=a[i] }
   _group(group,matrix.mat4_mul(base,m))
}

fn _loose(list world) {
   ;; Pieces that came off lie where their bodies are.
   gfx.set_unlit(false)
   for g in _cv_groups.keys() {
      def group=_cv_groups[g]
      if !bool(group["off"]) || group["at"].len!=2 { continue }
      def p=group["at"][0],q=group["at"][1],c=centre(g)
      _from_quat(_cv_mat,float(q[0]),float(q[1]),float(q[2]),float(q[3]),float(p[0]),float(p[1]),float(p[2]))
      for k in range(3) { _cv_mat[14+k]=float(p[k])-float(_cv_mat[2+k])*float(c[0])-float(_cv_mat[6+k])*float(c[1])-float(_cv_mat[10+k])*float(c[2]) }
      _group(g,matrix.mat4_mul(world,_cv_mat))
   }
   for i in range(4) {
      def at=_cv_rolling[i]
      if at.len!=4 { continue }
      ;; [place, quaternion, width scale, radius scale]
      def p=at[0],q=at[1]
      _from_quat(_cv_mat,float(q[0]),float(q[1]),float(q[2]),float(q[3]),float(p[0]),float(p[1]),float(p[2]))
      for k in range(3) { _cv_mat[2+k]=float(_cv_mat[2+k])*float(at[2]) _cv_mat[6+k]=float(_cv_mat[6+k])*float(at[3]) _cv_mat[10+k]=float(_cv_mat[10+k])*float(at[3]) }
      def m=matrix.mat4_mul(world,_cv_mat)
      if _covered==8 {
         _from_quat(_cv_mat,float(q[0]),float(q[1]),float(q[2]),float(q[3]),float(p[0]),float(p[1]),float(p[2]))
         for k in range(3) { _cv_mat[14+k]=float(p[k])+0.175*float(_cv_mat[6+k])-(i<2 ? 0.73 : -0.73)*float(_cv_mat[10+k]) }
         _group(i<2 ? "moto_f" : "moto_r",matrix.mat4_mul(world,_cv_mat))
      } else { _group(to_str(_cv_set[2]),m) _group(to_str(_cv_set[3]),m) }
   }
   gfx.set_unlit(true)
   gfx.set_model_matrix(world)
}

fn _moving(str g) bool { g=="needle" || g=="rotor" || g=="shock" || g=="link" || g=="drive" || g=="diff" || str.startswith(g,"tyre") || str.startswith(g,"rim") || g=="hub" || g=="steer" || g=="lever" || g=="pedal_0" || g=="pedal_1" || g=="pedal_2" }

fn _cv_glass(str g) bool { g.len>5 && g[:5]=="glass" }

fn _vertex(int i,f64 x,f64 y,f64 z,int color) { store_vertex64_typed(_cv_verts,i,x,y,z,0.0,0.0,color) }

fn draw_glass(list world,list eye) {
   "Panes, cracks and holes, after everything solid. A grazing reflection stays transparent from the driver seat."
   if _cv_parts.len==0 { return }
   def m=_cv_base
   def f64 px=float(m[14]),py=float(m[15]),pz=float(m[16])
   gfx.set_model_matrix(world)
   if !gfx.world_box_visible(px,py,pz,3.4,3.0,3.4) { return }
   def f64 ax=float(m[2]),ay=float(m[3]),az=float(m[4]),bx=float(m[6]),by=float(m[7]),bz=float(m[8]),cx=float(m[10]),cy=float(m[11]),cz=float(m[12])
   ;; The eye in the car's frame, so vertices need no turning to be shaded.
   def f64 ox=float(eye[0])-px,oy=float(eye[1])-py,oz=float(eye[2])-pz
   def f64 ex=ox*ax+oy*ay+oz*az,ey=ox*bx+oy*by+oz*bz,ez=ox*cx+oy*cy+oz*cz
   def bool within=abs(ex)<0.75 && ey>0.1 && ey<0.95 && ez<0.9 && ez> -1.5
   mut int n=0
   for g in PANES() {
      if !_cv_groups.contains(g) { continue }
      def group=_cv_groups[g]
      if float(group["broken"])>=2.0 || bool(group["off"]) || bool(group["hide"]) { continue }
      ;; A door's window goes with the door.
      mut str door=g=="glass_door_l" ? "door_l" : (g=="glass_door_r" ? "door_r" : "")
      if door!="" && !_cv_groups.contains(door) { door="" }
      if door!="" && bool(_cv_groups[door]["off"]) { continue }
      def turn=door!="" ? _cv_groups[door]["swing"] : []
      mut f64 tc=1.0,ts=0.0,hx=0.0,hz=0.0
      if turn.len==3 && int(turn[0])==1 { tc=cos(float(turn[1])) ts=sin(float(turn[1])) hx=float(turn[2][0]) hz=float(turn[2][2]) }
      def f64 hurt=low(1.0,float(group["broken"]))
      for part in group["parts"] {
         def ptr p=part["pos"],nor=part["nor"],idx=part["idx"]
         def int t=3*int(part["tris"])
         mut int i=0
         while i<t && n<GLASS_VERTS {
            def int k=3*int(load32(idx,4*i))
            mut f64 x=read_f(p,k),y=read_f(p,k+1),z=read_f(p,k+2),u=read_f(nor,k),w=read_f(nor,k+2)
            def f64 h=read_f(nor,k+1)
            if ts!=0.0 { def f64 dx=x-hx,dz=z-hz x=hx+dx*tc+dz*ts z=hz-dx*ts+dz*tc def f64 u1=u*tc+w*ts w= -u*ts+w*tc u=u1 }
            def f64 vx=ex-x,vy=ey-y,vz=ez-z
            def f64 face=abs(vx*u+vy*h+vz*w)/sqrt(vx*vx+vy*vy+vz*vz+1e-9)
            def f64 f=1.0-face,f2=f*f,edge=f2*f2
            ;; Up in the pane it mirrors sky, low down the ground.
            def f64 up=low(1.0,high(0.0,h*0.8+0.35))
            def f64 alpha=within ? 0.015+0.045*edge+0.09*hurt : 0.105+0.36*edge+0.16*hurt
            def f64 tone=within ? 0.58 : 0.37+0.24*up+0.29*edge
            _vertex(n,px+ax*x+bx*y+cx*z,py+ay*x+by*y+cy*z,pz+az*x+bz*y+cz*z,_pack(tone*0.90,tone*1.0,tone*1.06,alpha))
            n+=1 i+=1
         }
      }
   }
   ;; Cracks: thin bright ribbons that face the eye.
   mut int i=0
   while i<_cv_lined && n+6<GLASS_VERTS {
      def int o=7*i
      def f64 x0=read_f(_cv_lines,o),y0=read_f(_cv_lines,o+1),z0=read_f(_cv_lines,o+2),x1=read_f(_cv_lines,o+3),y1=read_f(_cv_lines,o+4),z1=read_f(_cv_lines,o+5)
      def f64 dx=x1-x0,dy=y1-y0,dz=z1-z0,vx=ex-x0,vy=ey-y0,vz=ez-z0
      mut f64 sx=dy*vz-dz*vy,sy=dz*vx-dx*vz,sz=dx*vy-dy*vx
      def f64 far=sqrt(vx*vx+vy*vy+vz*vz),s=high(0.0011,0.0011*far*0.6)/sqrt(sx*sx+sy*sy+sz*sz+1e-18)
      sx*=s sy*=s sz*=s
      ;; Lift toward the eye, off the pane.
      def f64 lift=0.004/far
      def f64 lx=vx*lift,ly=vy*lift,lz=vz*lift
      def int tint=_pack(0.92,0.96,1.0,0.62)
      _seen(n,x0+sx+lx,y0+sy+ly,z0+sz+lz,tint) _seen(n+1,x0-sx+lx,y0-sy+ly,z0-sz+lz,tint) _seen(n+2,x1-sx+lx,y1-sy+ly,z1-sz+lz,tint)
      _seen(n+3,x0+sx+lx,y0+sy+ly,z0+sz+lz,tint) _seen(n+4,x1-sx+lx,y1-sy+ly,z1-sz+lz,tint) _seen(n+5,x1+sx+lx,y1+sy+ly,z1+sz+lz,tint)
      n+=6 i+=1
   }
   ;; Holes: a dark disc in a bare metal ring.
   for hole in _cv_holes {
      def str g=to_str(hole[0])
      if !_cv_groups.contains(g) { continue }
      if bool(_cv_groups[g]["off"]) || _cv_groups[g]["swing"].len>0 || n+72>GLASS_VERTS { continue }
      def f64 nx=float(hole[4]),ny=float(hole[5]),nz=float(hole[6])
      mut f64 ux=abs(ny)<0.9 ? nz : 0.0,uy=abs(ny)<0.9 ? 0.0 : -nz,uz=abs(ny)<0.9 ? -nx : ny
      def f64 l=1.0/sqrt(ux*ux+uy*uy+uz*uz+1e-12)
      ux*=l uy*=l uz*=l
      def f64 wx=ny*uz-nz*uy,wy=nz*ux-nx*uz,wz=nx*uy-ny*ux
      for ring in [[0.020,0.003,0.50,0.50,0.52,0.85],[0.011,0.0042,0.015,0.015,0.018,1.0]] {
         def f64 r=float(ring[0]),h=float(ring[1])
         def int ink=_pack(float(ring[2]),float(ring[3]),float(ring[4]),float(ring[5]))
         def f64 x=float(hole[1])+nx*h,y=float(hole[2])+ny*h,z=float(hole[3])+nz*h
         for k in range(8) {
            def f64 a=0.785398*float(k),b=a+0.785398
            _seen(n,x,y,z,ink)
            _seen(n+1,x+r*(ux*cos(a)+wx*sin(a)),y+r*(uy*cos(a)+wy*sin(a)),z+r*(uz*cos(a)+wz*sin(a)),ink)
            _seen(n+2,x+r*(ux*cos(b)+wx*sin(b)),y+r*(uy*cos(b)+wy*sin(b)),z+r*(uz*cos(b)+wz*sin(b)),ink)
            n+=3
         }
      }
   }
   n=_draw_shards(n,eye)
   if n>0 { gfx.draw_effect_vertices(_cv_verts,n,false) }
}

fn _seen(int i,f64 x,f64 y,f64 z,int color) {
   ;; A vertex given on the car.
   def m=_cv_base
   _vertex(i,float(m[14])+float(m[2])*x+float(m[6])*y+float(m[10])*z,float(m[15])+float(m[3])*x+float(m[7])*y+float(m[11])*z,float(m[16])+float(m[4])*x+float(m[8])*y+float(m[12])*z,color)
}
