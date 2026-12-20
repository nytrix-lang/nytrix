#!/usr/bin/env ny

;; Historical reference fixture: exact original bridge/foliage capture and streaming semantics.
;; Not part of the production River Crossing application.
;; Voxel lab: live destruction, streamed physics, indirect lighting,
;; deterministic foliage and native greedy-meshed landscapes. Owns the scene
;; states, controls, camera interaction and renderer lifetime.
module labs.voxel_reference(
   create,select_mode,command,can_cut,step,camera,orbit,zoom,reset_camera,
   camera_matrices,prepare,draw,release,DESTRUCTION,FOLIAGE,INITIAL_SEED,
   TERRAIN,SEED_MIN,SEED_MAX,controls,panel_height,frame,input_state,route_event,
   apply_action,run)
use core
use core.os (exit)
use core.common as common
use core.os.args as cli
use core.math (atan2,clamp,cos,fmod,max,min,pow,sin,sqrt,PI,TAU)
use core.str as str
use core.math.physics.storage as st
use core.math.physics.solver as solver
use core.math.physics.voxel as vox
use core.math.physics.bvh (read_f,write_f)
use core.os.render as gfx
use core.os.render.viewer.geometry.matrix as mat
use core.os.render.backend.vk as vk
use core.os.render.viewer.diagnostics.dump as dump
use core.os.render.viewer.voxel.scene as scene
use core.os.render.viewer.voxel.meshing as surface
use core.os.render.viewer.voxel.landscape as land
use core.os.render.viewer.geometry.foliage as foliage
use core.os.render.viewer.engine.shell as ui_shell
use core.os.render.viewer.toolkit.gui as gui
use core.os.render.viewer.toolkit.theme as appearance
use core.os.render.viewer.host.app as app
use core.os.render.viewer.host.runtime as runtime
use core.os.render.window as win

;; Persistent scene state and simulation commands.
def int DESTRUCTION=0
def int FOLIAGE=1
def int TERRAIN=2
def int INITIAL_SEED=24681357
def int SEED_MIN=0
def int SEED_MAX=4294967295
def int FLOOR_COLOR=0xffa4aaa9

fn _bridge(bool presentation=false) dict {
   ;; The small reference bridge remains the exact legacy regression scene.
   ;; The interactive chamber is a real two-stage, 39-cell test assembly.
   def int nx=presentation ? 7 : 5
   def int ny=presentation ? 5 : 3
   def int nz=presentation ? 3 : 1
   def f64 size=presentation ? 0.65 : 1.0
   def int volume=nx*ny*nz
   def list fuse=presentation ? [3,3,1] : [2,1,0]
   def ptr w=st.create(presentation ? 113 : 65)
   assert(w,"physics world")
   write_f(w,8,presentation ? -9.81 : 0.0)
   if presentation {
      ;; Match the visible platform extents. The two static floors stay
      ;; resident while their dynamic assemblies stream independently.
      for i in range(2) {
         assert(st.add_body(w,st.STATIC,st.BOX,float(i)*12.0,-0.75,0.0,4.5,0.75,3.5),"chamber floor")
      }
   } else {
      assert(st.add_body(w,st.STATIC,st.BOX,6.0,-0.5,0.0,12.0,0.5,5.0),"floor collider")
   }
   def ptr p=scene.create(w,2,1,presentation ? 56 : 24)
   assert(p,"resident scene")
   def ptr cells=zalloc(volume)
   assert(cells,"bridge cells")
   if presentation {
      ;; Two terraced pedestals, narrow sacrificial necks, overhanging
      ;; crossheads and a single central fuse. Every visible cell is a
      ;; real compound collision shape, not a decorative fracture effect.
      for z in range(nz) {
         for y in range(ny) {
            for x in range(nx) {
               def int local=x<3 ? x : x>3 ? 6-x : -1
               def bool solid=local>=0 && (y==0 ||
                  ((y==1 || y==2) && local==1 && z==1) ||
                  (y==3 && (z==1 || local==1)) ||
                  (y==4 && z==1))
               if solid || (x==3 && y==3 && z==1) { store8(cells,1,x+nx*(y+ny*z)) }
            }
         }
      }
   } else {
      for y in range(3) {
         store8(cells,1,5*y)
         store8(cells,1,5*y+1)
         store8(cells,1,5*y+3)
         store8(cells,1,5*y+4)
      }
      store8(cells,1,7)
   }
   def f64 ox=-float(nx)*size*0.5
   def f64 oy=presentation ? 0.025 : 0.6
   def f64 oz=-float(nz)*size*0.5
   def f64 mass=presentation ? 0.16 : 1.0
   assert(scene.register(p,cells,volume,nx,ny,nz,ox,oy,oz,size,0xff5569ee,mass)==0,"first chamber")
   assert(scene.register(p,cells,volume,nx,ny,nz,ox+12.0,oy,oz,size,0xffe6aa48,mass)==1,"second chamber")
   if presentation {
      ;; Warm amber marks the actual removable joints; the two chambers
      ;; have distinct ceramic/metal albedos for the real diffuse bounce.
      for chunk in range(2) {
         for z in range(nz) {
            for y in range(ny) {
               for x in range(nx) {
                  if load8(cells,x+nx*(y+ny*z))==0 { continue }
                  def bool joint=(x==3 && y==3 && z==1) || ((x==1 || x==5) && y==2 && z==1)
                  def int color=joint ? 0xff65c4ff : chunk==0 ?
                  (y==0 ? 0xff80776a : y==4 ? 0xffe2e7e8 : 0xffa3cc63) :
                  (y==0 ? 0xff8e7871 : y==4 ? 0xffe2e7e8 : 0xffe5a56f)
                  assert(scene.set_cell_color(p,chunk,x,y,z,color),"chamber cell finish")
               }
            }
         }
      }
   }
   free(cells)
   assert(scene.stream(p,0.0,2.0,0.0,8.0)==1,"initial residency")
   {"world":w,"scene":p,"chunk":0,"gi":true,"paused":false,"steps":0,"revision":0,
      "prepare_count":0,"presentation":presentation,"fuse":fuse,"impact":1,"gravity":presentation,"slow":false}
}

fn _release_bridge(dict bridge) {
   def ptr p=bridge.get("scene",0)
   def ptr w=bridge.get("world",0)
   if p { scene.release(p) }
   if w { st.destroy(w) }
   bridge["scene"]=0
   bridge["world"]=0
}

fn _new_tree(int seed) dict {
   def tree=foliage.create(seed)
   assert(tree && int(tree.get("faces",0))>0,"procedural foliage geometry")
   tree
}

fn _default_camera() dict { {"yaw":0.0,"pitch":0.0,"zoom":1.0,"ortho":false} }

fn _make_landscape(dict s,int seed,int biome,bool greedy,bool ambient) bool {
   if seed<SEED_MIN || seed>SEED_MAX || biome<0 || biome>=3 { return false }
   def t=ticks()
   def dict next=land.create(seed,biome,greedy,ambient,bool(s.get("static_gpu",false)))
   if next.len==0 { return false }
   def dict old=s.get("terrain",{})
   if old.len>0 { _=land.release(old) }
   next["build_ms"]=float(ticks()-t)/1000000.0
   s["terrain"]=next
   s["terrain_seed"]=seed
   s["biome"]=biome
   s["greedy"]=greedy
   s["ambient"]=ambient
   true
}

fn select_mode(dict s,int mode) bool {
   if mode!=DESTRUCTION && mode!=FOLIAGE && mode!=TERRAIN { return false }
   if mode==DESTRUCTION && !s.get("bridge",{}).len { s["bridge"]=_bridge(bool(s.get("presentation",false))) }
   if mode==FOLIAGE && !s.get("tree",{}).len { s["tree"]=_new_tree(int(s.get("seed",INITIAL_SEED))) }
   if mode==TERRAIN && !s.get("terrain",{}).len {
      if !_make_landscape(s,int(s.get("terrain_seed",INITIAL_SEED)),int(s.get("biome",0)),bool(s.get("greedy",true)),bool(s.get("ambient",true))) { return false }
   }
   s["mode"]=mode
   true
}

fn create(int mode=DESTRUCTION,int seed=INITIAL_SEED,bool static_gpu=false,int biome=0,bool presentation=false) dict {
   assert(seed>=SEED_MIN && seed<=SEED_MAX,"four-byte foliage seed")
   def s={"mode":mode,"seed":seed,"bridge":{},"tree":{},"terrain":{},"terrain_seed":seed,
      "biome":biome,"greedy":true,"ambient":true,"static_gpu":static_gpu,"presentation":presentation,
      "bridge_camera":_default_camera(),"tree_camera":_default_camera(),"terrain_camera":_default_camera(),
      "view":mat.mat4_identity(),"vp":mat.mat4_identity(),"identity":mat.mat4_identity()}
   assert(select_mode(s,mode),"voxel scene mode")
   s
}

fn _cell_owner(dict bridge,int x,int y,int z) int {
   def ptr w=bridge.get("world",0)
   def ptr p=bridge.get("scene",0)
   def chunk=int(bridge.get("chunk",0))
   if !w || !scene.resident(p,chunk) { return 0 }
   ;; A restored chunk may contain two live fragments. Query actual resident
   ;; cell handles rather than caching a second, possibly stale cut flag.
   mut i=0
   while true {
      def root=scene.root(p,chunk,i)
      if !root { return 0 }
      if vox.cell_handle(w,root,x,y,z) { return root }
      i+=1
   }
   0
}

fn _can_split(dict bridge) bool {
   def list fuse=bridge.get("fuse",[2,1,0])
   _cell_owner(bridge,int(fuse[0]),int(fuse[1]),int(fuse[2]))!=0
}

fn _can_shatter(dict bridge) bool {
   bool(bridge.get("presentation",false)) && !_can_split(bridge) &&
   (_cell_owner(bridge,1,2,1)!=0 || _cell_owner(bridge,5,2,1)!=0)
}

fn _fragments(dict bridge) int {
   def ptr p=bridge.get("scene",0)
   mut int n=0
   while scene.root(p,int(bridge.get("chunk",0)),n) { n+=1 }
   n
}

fn _kick(dict bridge,int handle,f64 x,f64 y,f64 z,f64 spin) bool {
   def ptr w=bridge.get("world",0)
   def int row=st.resolve(w,handle)
   if !row { return false }
   def f64 inverse=read_f(w,row+6)
   if !(inverse>0.0) { return false }
   ;; Scale impulse by actual fragment mass. The control therefore means
   ;; a consistent change in velocity even when compound topology changes.
   if !solver.impulse(w,handle,x/inverse,y/inverse,z/inverse) { return false }
   write_f(w,row+20,read_f(w,row+20)+spin*0.18)
   write_f(w,row+21,read_f(w,row+21)+spin*0.45)
   write_f(w,row+22,read_f(w,row+22)+spin)
   true
}

fn can_cut(dict s) bool {
   "Whether the selected, resident bridge still has its connecting voxel."
   int(s.get("mode"))==DESTRUCTION && _can_split(s.get("bridge",{}))
}

fn _split(dict bridge) bool {
   if !_can_split(bridge) { return false }
   def ptr w=bridge.get("world",0)
   def ptr p=bridge.get("scene",0)
   def chunk=int(bridge.get("chunk",0))
   def list fuse=bridge["fuse"]
   if scene.cut(p,chunk,int(fuse[0]),int(fuse[1]),int(fuse[2]))!=2 { return false }
   def a=scene.root(p,chunk,0)
   def b=scene.root(p,chunk,1)
   def left=read_f(w,st.resolve(w,a))<read_f(w,st.resolve(w,b)) ? a : b
   def right=left==a ? b : a
   if bridge.get("presentation",false) {
      def f64 strength=[0.6,1.15,1.8][int(bridge.get("impact",1))]
      assert(_kick(bridge,left,-strength,strength*0.6,0.20,-strength*0.65),"left release")
      assert(_kick(bridge,right,strength,strength*0.6,-0.20,strength*0.65),"right release")
   } else {
      assert(solver.impulse(w,left,-5.0,0.0,0.0),"left impulse")
      assert(solver.impulse(w,right,5.0,0.0,0.0),"right impulse")
   }
   bridge["revision"]=int(bridge.get("revision",0))+1
   true
}

fn _shatter(dict bridge) bool {
   if !_can_shatter(bridge) { return false }
   def ptr p=bridge["scene"]
   def ptr w=bridge["world"]
   def int chunk=int(bridge["chunk"])
   mut bool changed=false
   for x in [1,5] {
      if _cell_owner(bridge,int(x),2,1) && scene.cut(p,chunk,int(x),2,1)==2 { changed=true }
   }
   if !changed { return false }
   def f64 power=[0.6,1.15,1.8][int(bridge.get("impact",1))]
   for side in range(2) {
      ;; Find by stable voxel identity, not fragile dense body indices.
      def int cap=_cell_owner(bridge,side==0 ? 1 : 5,4,1)
      def int base=_cell_owner(bridge,side==0 ? 1 : 5,0,1)
      def f64 sign=side==0 ? -1.0 : 1.0
      if cap { assert(_kick(bridge,cap,sign*power*0.45,power*0.9,sign*0.55,sign*power),"cap separation") }
      if base { assert(_kick(bridge,base,sign*power*0.2,0.0,-sign*0.3,-sign*power*0.3),"base recoil") }
   }
   bridge["revision"]=int(bridge.get("revision",0))+1
   true
}

fn _stream(dict bridge,int chunk) bool {
   if chunk<0 || chunk>1 { return false }
   def ptr p=bridge.get("scene",0)
   if scene.stream(p,float(chunk)*12.0,2.0,0.0,8.0)!=1 { return false }
   bridge["chunk"]=chunk
   bridge["revision"]=int(bridge.get("revision",0))+1
   true
}

fn _advance(dict bridge) bool {
   def ptr w=bridge.get("world",0)
   if !solver.step(w) { return false }
   bridge["steps"]=int(bridge.get("steps",0))+1
   true
}

fn _regenerate(dict s,int seed) bool {
   if seed<SEED_MIN || seed>SEED_MAX { return false }
   def next=_new_tree(seed)
   assert(foliage.release(s.get("tree")),"old tree released")
   s["tree"]=next
   s["seed"]=seed
   true
}

fn command(dict s,str action,any value=nil) bool {
   "Use the same commands for buttons, keyboard input and deterministic tests."
   if action=="destruction" { return select_mode(s,DESTRUCTION) }
   if action=="foliage" { return select_mode(s,FOLIAGE) }
   if action=="terrain" { return select_mode(s,TERRAIN) }
   if action=="camera_reset" { return reset_camera(s) }
   if action=="projection" {
      def cam=camera(s)
      cam["ortho"]=!cam.get("ortho",false)
      return true
   }
   if int(s.get("mode"))==TERRAIN {
      def int seed=int(s.get("terrain_seed",INITIAL_SEED))
      def int biome=int(s.get("biome",0))
      def bool greedy=bool(s.get("greedy",true))
      def bool ambient=bool(s.get("ambient",true))
      if action=="terrain_greedy" { return _make_landscape(s,seed,biome,!greedy,ambient) }
      if action=="terrain_ao" { return _make_landscape(s,seed,biome,greedy,!ambient) }
      if action=="biome" && is_int(value) { return _make_landscape(s,seed,int(value),greedy,ambient) }
      if action=="reset_seed" { return _make_landscape(s,INITIAL_SEED,biome,greedy,ambient) }
      if action=="regenerate" {
         if !is_nil(value) && !is_int(value) { return false }
         return _make_landscape(s,is_nil(value) ? (seed==SEED_MAX ? SEED_MIN : seed+1) : int(value),biome,greedy,ambient)
      }
      return false
   }
   if int(s.get("mode"))==FOLIAGE {
      if action=="reset_seed" { return _regenerate(s,INITIAL_SEED) }
      if action!="regenerate" { return false }
      if !is_nil(value) {
         if !is_int(value) { return false }
         return _regenerate(s,int(value))
      }
      def seed=int(s.get("seed"))
      return _regenerate(s,seed==SEED_MAX ? SEED_MIN : seed+1)
   }
   def bridge=s.get("bridge")
   match action {
      "cut" -> { return _split(bridge) }
      "shatter" -> { return _shatter(bridge) }
      "impact" -> {
         if !bridge.get("presentation",false) { return false }
         bridge["impact"]=(int(bridge.get("impact",1))+1)%3
         return true
      }
      "slow" -> {
         if !bridge.get("presentation",false) { return false }
         bridge["slow"]=!bridge.get("slow",false)
         return true
      }
      "gravity" -> {
         if !bridge.get("presentation",false) { return false }
         def ptr w=bridge["world"]
         def bool enabled=!bridge.get("gravity",true)
         bridge["gravity"]=enabled
         write_f(w,8,enabled ? -9.81 : 0.0)
         for i in range(_fragments(bridge)) { st.wake(w,st.resolve(w,scene.root(bridge["scene"],int(bridge["chunk"]),i))) }
         return true
      }
      "near" -> { return _stream(bridge,0) }
      "far" -> { return _stream(bridge,1) }
      "gi" -> { bridge["gi"]=!bridge.get("gi",true) return true }
      "pause" -> { bridge["paused"]=true return true }
      "play" -> { bridge["paused"]=false return true }
      "toggle_pause" -> { bridge["paused"]=!bridge.get("paused",false) return true }
      "step" -> { return bool(bridge.get("paused",false)) && _advance(bridge) }
      "reset" -> {
         def paused=bool(bridge.get("paused",false))
         _release_bridge(bridge)
         def next=_bridge(bool(s.get("presentation",false)))
         next["paused"]=paused
         next["impact"]=bridge.get("impact",1)
         next["slow"]=bridge.get("slow",false)
         next["gravity"]=bridge.get("gravity",false)
         write_f(next["world"],8,next["gravity"] ? -9.81 : 0.0)
         s["bridge"]=next
         return true
      }
      _ -> {}
   }
   false
}

fn step(dict s) bool {
   "Advance one simulation tick only when the bridge is visible and playing."
   if int(s.get("mode"))!=DESTRUCTION { return true }
   def bridge=s.get("bridge")
   bool(bridge.get("paused",false)) || _advance(bridge)
}

fn camera(dict s) dict {
   "Relative yaw, pitch (radians) and distance multiplier for the active scene."
   def int mode=int(s.get("mode"))
   s.get(mode==TERRAIN ? "terrain_camera" : mode==FOLIAGE ? "tree_camera" : "bridge_camera")
}

fn _base_offset(int mode) list {
   mode==TERRAIN ? [43.0,34.0,47.0] : mode==FOLIAGE ? [22.0,11.0,29.0] : [5.0,4.0,8.4]
}

fn _base_pitch(int mode) f64 {
   def v=_base_offset(mode)
   def x,y,z=float(v[0]),float(v[1]),float(v[2])
   atan2(y,sqrt(x*x+z*z))
}

fn orbit(dict s,f64 yaw_delta,f64 pitch_delta) bool {
   "Orbit the active scene, keeping the camera above the ground and away from the poles."
   if __flt_is_nan(yaw_delta) || __flt_is_inf(yaw_delta) || __flt_is_nan(pitch_delta) || __flt_is_inf(pitch_delta) { return false }
   def cam=camera(s)
   mut yaw=fmod(float(cam.get("yaw"))+fmod(yaw_delta,TAU),TAU)
   if yaw>PI { yaw-=TAU }
   elif yaw< -PI { yaw+=TAU }
   def base=_base_pitch(int(s.get("mode")))
   cam["yaw"]=yaw
   cam["pitch"]=clamp(float(cam.get("pitch"))+pitch_delta,0.08-base,1.35-base)
   true
}

fn zoom(dict s,f64 factor) bool {
   "Multiply the active camera distance; factors above one zoom out."
   if !(factor>0.0) || __flt_is_inf(factor) { return false }
   def cam=camera(s)
   cam["zoom"]=clamp(float(cam.get("zoom"))*factor,0.45,2.2)
   true
}

fn reset_camera(dict s) bool {
   "Restore the original deterministic camera for the active mode only."
   def cam=camera(s)
   cam["yaw"]=0.0
   cam["pitch"]=0.0
   cam["zoom"]=1.0
   cam["ortho"]=false
   true
}

fn _view(dict s,int mode) list {
   def view=s.get("view")
   def cam=camera(s)
   def center=mode==DESTRUCTION ? float(s.get("bridge").get("chunk"))*12.0 : 0.0
   def target_y=mode==TERRAIN ? 7.0 : mode==FOLIAGE ? 10.0 : s.get("presentation",false) ? 1.0 : 1.4
   def yaw,pitch,scale=float(cam.get("yaw")),float(cam.get("pitch")),float(cam.get("zoom"))
   ;; Preserve the exact old camera literals at the default state, avoiding
   ;; trigonometric round-off in deterministic legacy framebuffer captures.
   if yaw==0.0 && pitch==0.0 && scale==1.0 {
      if mode==FOLIAGE { return mat.mat4_look_at_into_xyz(22.0,21.0,29.0,0.0,10.0,0.0,0.0,1.0,0.0,view) }
      if mode==DESTRUCTION && !s.get("presentation",false) { return mat.mat4_look_at_into_xyz(center+5.0,5.4,8.4,center,1.4,0.0,0.0,1.0,0.0,view) }
   }
   def v=_base_offset(mode)
   def x,y,z=float(v[0]),float(v[1]),float(v[2])
   def distance=sqrt(x*x+y*y+z*z)*scale
   def azimuth=atan2(x,z)+yaw
   def elevation=_base_pitch(mode)+pitch
   def radius=distance*cos(elevation)
   mat.mat4_look_at_into_xyz(center+radius*sin(azimuth),target_y+distance*sin(elevation),radius*cos(azimuth),
      center,target_y,0.0,0.0,1.0,0.0,view)
}

fn prepare(dict s,bool gpu_raster=true) int {
   "Prepare the active scene before beginning its frame."
   if int(s.get("mode"))==FOLIAGE { return int(s.get("tree").get("faces",0))*6 }
   if int(s.get("mode"))==TERRAIN { return int(s.get("terrain").get("quads",0))*6 }
   def bridge=s.get("bridge")
   def ptr p=bridge.get("scene",0)
   def center=float(bridge.get("chunk",0))*12.0
   ;; Reuse the prepared native surface until a solver tick, edit, stream
   ;; or lighting change invalidates it. Paused redraws never retrace GI.
   def str key=to_str(bridge.get("steps",0))+":"+to_str(bridge.get("revision",0))+":"+to_str(bridge.get("gi"))+":"+to_str(gpu_raster)
   if key==bridge.get("prepared_key","") { return int(bridge.get("prepared_vertices",0)) }
   def t=ticks()
   def bool chamber=bool(bridge.get("presentation",false))
   def int color=chamber ? 0xff9a9384 : FLOOR_COLOR
   def int n=scene.prepare(p,center-(chamber ? 4.0 : 5.0),0.0,chamber ? -3.0 : -4.0,chamber ? 8 : 10,chamber ? 6 : 8,1.0,color,bool(bridge.get("gi",true)),gpu_raster)
   if n>0 {
      bridge["prepared_key"]=key
      bridge["prepared_vertices"]=n
      bridge["prepare_count"]=int(bridge.get("prepare_count",0))+1
      bridge["prepare_ms"]=float(ticks()-t)/1000000.0
   }
   n
}

fn camera_matrices(dict s,f64 width,f64 height,f64 visible_height=0.0,bool presentation=false) list {
   "Update the active scene's camera for the framebuffer and optional dock opening."
   if !(width>0.0 && height>0.0) { return [] }
   def int mode=int(s.get("mode"))
   def f64 fov=mode==TERRAIN ? 0.80 : mode==FOLIAGE ? 0.85 : 0.80
   def f64 far=mode==TERRAIN ? 240.0 : mode==FOLIAGE ? 120.0 : 100.0
   def f64 aspect=width/height
   def f64 fit=presentation ? max(mode==DESTRUCTION ? 1.28 : mode==FOLIAGE ? 1.22 : 1.10,0.98/aspect) : visible_height>0.0 ? max(1.0,1.2/aspect) : 1.0
   def cam=camera(s)
   mut list projection=[]
   if cam.get("ortho",false) {
      def offset=_base_offset(mode)
      def x,y,z=float(offset[0]),float(offset[1]),float(offset[2])
      def f64 half=sqrt(x*x+y*y+z*z)*sin(fov*0.5)/cos(fov*0.5)*float(cam.get("zoom",1.0))*fit
      projection=mat.mat4_ortho(-half*aspect,half*aspect,-half,half,0.1,far)
   } else {
      def f64 angle=fit==1.0 ? fov : 2.0*atan2(fit*sin(fov*0.5),cos(fov*0.5))
      projection=mat.mat4_perspective(angle,aspect,0.1,far)
   }
   if visible_height>0.0 && visible_height<height {
      def ratio=visible_height/height
      ;; Leave a small margin around the interactive plinth.
      _=ui_shell.dock_projection(projection,0.0,1.0-ratio+(presentation ? 0.10*ratio : 0.0),ratio)
   }
   def list view=_view(s,mode)
   [projection,view,mat.mat4_mul_into(projection,view,s.get("vp"))]
}

fn _display(dict s,int mode) dict {
   ;; Presentation geometry is independent of the physics receiver and
   ;; foliage volume. Never change the legacy geometry-only captures.
   def str key=mode==FOLIAGE ? "tree_display" : "bridge_display"
   def dict old=s.get(key,{})
   if old.len>0 { return old }
   def int nx=mode==FOLIAGE ? 19 : 18
   def int nz=mode==FOLIAGE ? 19 : 14
   def int ny=3
   def f64 size=mode==FOLIAGE ? 1.0 : 0.5
   def ptr p=zalloc(nx*ny*nz)
   if !p { return {} }
   defer { free(p) }
   for z in range(nz) {
      for x in range(nx) {
         for y in range(ny) {
            def bool edge=x==0 || z==0 || x==nx-1 || z==nz-1
            mut int kind=0
            if mode==DESTRUCTION {
               ;; A stepped steel base and a thin safety stripe surrounding
               ;; the actual receiver. The physical collision plane stays
               ;; at y=0; these surfaces never overlap it.
               kind=y==0 ? (edge ? 0 : 1) : y==1 ? 2 : edge ? ((x+z)%4<2 ? 3 : 1) : 4
            } else {
               kind=y==0 ? 1 : y==1 ? 2 : edge ? 2 : (x==3 || z==3) ? 4 : 3
            }
            store8(p,kind,x+nx*(y+ny*z))
         }
      }
   }
   def list palette=mode==FOLIAGE ? [0,0xff484f58,0xff647d88,0xff668e53,0xffa4b9c9] : [0,0xff3f3933,0xff6a5e50,0xff63c2e9,0xff867b6c]
   def dict built=surface.build(p,nx,ny,nz,palette,true,true,bool(s.get("static_gpu",false)),
      [-float(nx)*size*0.5,-float(ny)*size-0.015,-float(nz)*size*0.5],size)
   if built.len>0 { s[key]=built }
   built
}

fn draw(dict s,f64 width,f64 height,f64 visible_height=0.0) bool {
   "Draw the prepared active scene through the same renderer and camera lifecycle."
   def bool presentation=visible_height>0.0 && visible_height<height
   def matrices=camera_matrices(s,width,height,visible_height,presentation)
   if matrices.len==0 { return false }
   def int mode=int(s.get("mode"))
   ;; The UI at the end of the last frame used an orthographic projection.
   ;; Restore the full perspective before submitting either native scene.
   gfx.set_projection(matrices[0])
   if !gfx.set_view_proj(matrices[2]) { return false }
   gfx.set_model_matrix(s.get("identity"))
   if mode==TERRAIN { return gfx.draw_mesh(s.get("terrain").get("mesh")) }
   if presentation {
      def dict decor=s.get(mode==FOLIAGE ? "tree_display" : "bridge_display",{})
      if decor.len>0 {
         if mode==DESTRUCTION {
            gfx.set_model_matrix(mat.mat4_translate(float(s.get("bridge").get("chunk"))*12.0,0.0,0.0))
         }
         _=gfx.draw_mesh(decor.get("mesh"))
         gfx.set_model_matrix(s.get("identity"))
      }
   }
   if mode==FOLIAGE {
      gfx.set_unlit(false)
      return gfx.draw_mesh(s.get("tree").get("mesh"))
   }
   def ptr p=s.get("bridge").get("scene",0)
   scene.draw(p)
}

fn release(dict s) bool {
   "Release all lazily built scenes exactly once before renderer shutdown."
   def bridge=s.get("bridge",{})
   if bridge.len { _release_bridge(bridge) s["bridge"]={} }
   def tree=s.get("tree",{})
   if tree.len {
      assert(foliage.release(tree),"release tree")
      s["tree"]={}
   }
   def dict terrain=s.get("terrain",{})
   if terrain.len { _=land.release(terrain) s["terrain"]={} }
   for key in ["bridge_display","tree_display"] {
      def dict decor=s.get(key,{})
      if decor.len { _=surface.release(decor) s[key]={} }
   }
   true
}

;; Contextual control dock.
fn _wide(f64 width) bool { width>=720.0*gui.scale() }

fn _workspace_palette() {
   ;; Local presentation, not a change to the shared Engine theme or the
   ;; user's saved preferences. Explicit theme overrides remain respected.
   def str preferred=appearance.preferred()
   _=gui.set_theme(preferred)
   if common.env_trim("NY_UI_THEME")!="" { return }
   if preferred!="dark" && preferred!="" { return }
   def dict colors=gui.generate_palette([0.055,0.077,0.100],[0.105,0.137,0.170],[0.36,0.80,0.70])
   if colors.len==0 { return }
   colors["window"]=[0.085,0.112,0.140,1.0]
   colors["bg_canvas"]=[0.055,0.077,0.100,1.0]
   colors["text"]=[0.91,0.94,0.96,1.0]
   colors["text_dim"]=[0.65,0.72,0.77,1.0]
   colors["border"]=[0.20,0.25,0.29,1.0]
   colors["surface"]=[0.13,0.17,0.21,1.0]
   colors["surface_hover"]=[0.16,0.21,0.25,1.0]
   colors["surface_active"]=[0.21,0.29,0.32,1.0]
   _=gui.apply_palette(colors)
}

fn panel_height(dict s,f64 width,f64 height) f64 {
   "Keep a usable scene opening. Short windows scroll the dock, not the camera."
   def int mode=int(s.get("mode"))
   def bool chamber=mode==DESTRUCTION && s.get("bridge",{}).get("presentation",false)
   def f64 target=_wide(width) ? (chamber ? 214.0 : mode==TERRAIN ? 208.0 : 178.0) : (chamber ? 354.0 : mode==TERRAIN ? 296.0 : 250.0)
   min(height*0.60,target*gui.scale())
}

fn _mix_color(list a,list b,f64 t) list {
   [float(a[0])*(1.0-t)+float(b[0])*t,float(a[1])*(1.0-t)+float(b[1])*t,float(a[2])*(1.0-t)+float(b[2])*t,1.0]
}

fn _control_style(str role,bool selected=false) dict {
   def list accent=gui.theme_color("accent")
   def list panel=gui.theme_color("window")
   def list surface=gui.theme_color("surface_hover")
   def list text=gui.theme_color("text")
   def list highlight=role=="fracture" ? [0.95,0.72,0.36,1.0] : accent
   def bool primary=role=="primary" || role=="fracture"
   def list bg=primary ? highlight : selected ? _mix_color(panel,accent,0.20) : surface
   def list ink=primary ? (appearance.light_canvas(highlight) ? [0.055,0.075,0.10,1.0] : [1.0,1.0,1.0,1.0]) : text
   def list hover=_mix_color(bg,text,0.10)
   def list edge=primary ? bg : selected ? _mix_color(bg,accent,0.45) : _mix_color(bg,gui.theme_color("border"),0.35)
   {"active":{"background":bg,"border":edge,"text":ink},
      "hovered":{"background":hover,"border":_mix_color(edge,accent,0.35),"text":ink},
      "pressed":{"background":_mix_color(bg,panel,0.23),"border":highlight,"text":ink},
      "disabled":{"background":_mix_color(panel,surface,0.32),"border":panel,"text":gui.theme_color("text_faint")}}
}

fn _button(str id,str label,str hint,bool enabled=true,bool selected=false) bool {
   gui.begin_disabled(!enabled)
   def str role=id=="cut" || id=="shatter" ? "fracture" : id=="apply_seed" ? "primary" : "secondary"
   def fired=gui.button(id,label,0.0,32.0*gui.scale(),_control_style(role,selected))
   gui.end_disabled()
   gui.tooltip(hint)
   enabled && fired
}

fn _simulation(dict s,dict bridge) str {
   def paused=bool(bridge.get("paused",false))
   def intact=can_cut(s)
   def bool chamber=bool(bridge.get("presentation",false))
   if chamber {
      def bool shatter=_can_shatter(bridge)
      gui.text_colored(intact ? "01   Release the central fuse" : shatter ? "02   Fracture the supports" : "03   Fragments released",intact || shatter ? "text" : "accent")
      gui.layout_row([0.0,0.0],6.0*gui.scale())
      mut str action=""
      if _button("cut","Release joint","Space: remove the amber central fuse and apply a mass-scaled impulse",intact) { action="cut" }
      if _button("shatter","Break supports","B: split the remaining supports into independent caps and bases",shatter) { action="shatter" }
      gui.layout_row([0.0,0.0,0.0],6.0*gui.scale())
      if _button("pause",paused ? "Play" : "Pause","P: toggle the simulation",true,paused) { action="toggle_pause" }
      if _button("step","Step","Period: advance one actual physics tick",paused) { action="step" }
      if _button("reset","Reset","R: restore both chambers and keep simulation settings") { action="reset" }
      return action
   }
   gui.text_colored(intact ? "Fracture   /   Intact" : "Fracture   /   Split",intact ? "text" : "accent")
   gui.layout_row([0.0,0.0,0.0,0.0],4.0*gui.scale())
   mut str action=""
   if _button("cut","Cut",intact ? "Space: remove the joining voxel and split the bridge" : "This resident bridge has already been cut",intact) { action="cut" }
   if _button("pause",paused ? "Play" : "Pause","P: toggle the 60 Hz simulation",true,paused) { action="toggle_pause" }
   if _button("step","Step","Period: advance exactly one physics tick while paused",paused) { action="step" }
   if _button("reset","Reset","R: rebuild both bridge chunks; keep the pause state") { action="reset" }
   action
}

fn _streaming(dict bridge) str {
   def chunk=int(bridge.get("chunk",0))
   def gi=bool(bridge.get("gi",true))
   def bool chamber=bool(bridge.get("presentation",false))
   gui.text(chamber ? "Chamber   /   Physics & light" : "Residency   /   Lighting")
   gui.layout_row([0.0,100.0*gui.scale()],4.0*gui.scale())
   def next=gui.tab_strip("chunk",chamber ? ["A / Jade","B / Azure"] : ["Near","Far"],chunk,0.0,32.0*gui.scale())
   gui.tooltip("Left / Right: switch resident chunks; cut fragments are saved when evicted")
   mut str action=next!=chunk ? (next==0 ? "near" : "far") : ""
   if _button("gi",gi ? "GI on" : "GI off","G: toggle indirect lighting from the real voxel scene",true,gi) { action="gi" }
   if chamber {
      gui.layout_row([0.0,0.0,0.0],6.0*gui.scale())
      if _button("impact",["Impact: Low","Impact: Mid","Impact: High"][int(bridge.get("impact",1))],"I: cycle the fracture impulse strength") { action="impact" }
      if _button("gravity",bridge.get("gravity",true) ? "Gravity" : "Zero-G","H: toggle actual world gravity",true,bridge.get("gravity",true)) { action="gravity" }
      if _button("slow",bridge.get("slow",false) ? "0.25x" : "1x speed","T: quarter-speed playback, unchanged solver timestep",true,bridge.get("slow",false)) { action="slow" }
   }
   action
}

fn _destruction(dict s,bool wide) str {
   def bridge=s.get("bridge",{})
   if wide { gui.begin_columns([1.25,1.0],12.0*gui.scale()) }
   mut str action=_simulation(s,bridge)
   if wide { gui.next_column() }
   else { gui.spacing(3.0) }
   def other=_streaming(bridge)
   if other!="" { action=other }
   if wide { gui.end_columns() }
   gui.spacing(3.0)
   def ptr w=bridge.get("world",0)
   def ptr p=bridge.get("scene",0)
   def paused=bool(bridge.get("paused",false))
   def bool chamber=bool(bridge.get("presentation",false))
   def int fragments=_fragments(bridge)
   def status=(paused ? "Paused" : bridge.get("slow",false) ? "Slow motion" : "Live")+"  |  "+(chamber ? to_str(fragments)+(fragments==1 ? " fragment" : " fragments") : "Chunk "+to_str(int(bridge.get("chunk",0))+1)+" / 2")+"  |  "+to_str(st.body_count(w))+" bodies  |  "+to_str(scene.face_count(p))+" faces"
   gui.text_colored(status,paused ? "warn" : "text_dim")
   gui.tooltip(status+"  |  "+to_str(bridge.get("steps",0))+" ticks  |  "+str.to_fixed(float(bridge.get("prepare_ms",0.0)),2)+" ms surface")
   action
}

fn _seed_value(str draft) int {
   def raw=str.strip(draft)
   if raw.len==0 || raw.len>10 { return -1 }
   for i in range(raw.len) {
      def c=load8(raw,i)
      if c<48 || c>57 { return -1 }
   }
   def value=int(str.atof(raw))
   value>=SEED_MIN && value<=SEED_MAX ? value : -1
}

fn _foliage(dict s,bool wide) str {
   def seed=int(s.get("seed",INITIAL_SEED))
   if int(s.get("ui_seed_source",-1))!=seed || int(s.get("ui_seed_mode",-1))!=FOLIAGE {
      s["ui_seed_source"]=seed
      s["ui_seed_mode"]=FOLIAGE
      s["ui_seed_draft"]=to_str(seed)
   }
   if wide { gui.begin_columns([0.65,1.0],12.0*gui.scale()) }
   def draft=gui.input_text("seed","Seed (unsigned 32-bit)",s.get("ui_seed_draft",to_str(seed)),"0 - 4294967295")
   s["ui_seed_draft"]=draft
   def candidate=_seed_value(draft)
   gui.tooltip("Edit a seed, then Apply. The current tree remains intact until you commit.")
   if wide { gui.next_column() }
   gui.text_colored(candidate<0 ? "Enter a seed from 0 to 4294967295" : "Procedural geometry",candidate<0 ? "warn" : "text")
   gui.layout_row([0.0,0.0,0.0],4.0*gui.scale())
   mut str action=""
   if _button("apply_seed","Apply seed","Generate the tree for the entered seed",candidate>=0) { action="seed:"+to_str(candidate) }
   if _button("regenerate","Next seed","R: regenerate with the next deterministic seed") { action="regenerate" }
   if _button("reset_seed","Reset seed","Restore the original foliage seed") { action="reset_seed" }
   if wide { gui.end_columns() }
   def tree=s.get("tree",{})
   def status="Seed "+to_str(seed)+"  |  "+to_str(tree.get("occupied",0))+" voxels  |  "+to_str(tree.get("faces",0))+" faces"
   gui.text_colored(status,"text_dim")
   gui.tooltip(status+"  |  "+to_str(tree.get("triangles",0))+" triangles")
   action
}

fn _terrain_controls(dict s,bool wide) str {
   def int seed=int(s.get("terrain_seed",INITIAL_SEED))
   if int(s.get("ui_seed_source",-1))!=seed || int(s.get("ui_seed_mode",-1))!=TERRAIN {
      s["ui_seed_source"]=seed
      s["ui_seed_mode"]=TERRAIN
      s["ui_seed_draft"]=to_str(seed)
   }
   if wide { gui.begin_columns([1.0,1.05],12.0*gui.scale()) }
   gui.text("Biome   /   Surface")
   def int biome=int(s.get("biome",0))
   def int selected=gui.tab_strip("biome",land.biomes(),biome,0.0,30.0*gui.scale())
   mut str action=selected!=biome ? "biome:"+to_str(selected) : ""
   gui.layout_row([0.0,0.0],4.0*gui.scale())
   if _button("terrain_greedy",s.get("greedy",true) ? "Greedy mesh" : "Unit faces","Merge equal shaded, coplanar faces; compare real triangle counts",true,s.get("greedy",true)) { action="terrain_greedy" }
   if _button("terrain_ao",s.get("ambient",true) ? "AO on" : "AO off","Toggle face-local ambient occlusion from neighboring voxels",true,s.get("ambient",true)) { action="terrain_ao" }
   if wide { gui.next_column() }
   else { gui.spacing(2.0) }
   def str draft=gui.input_text("seed","Seed",s.get("ui_seed_draft",to_str(seed)),"0 - 4294967295")
   s["ui_seed_draft"]=draft
   def int candidate=_seed_value(draft)
   gui.layout_row([0.0,0.0,0.0],4.0*gui.scale())
   if _button("apply_seed","Apply","Commit exact unsigned 32-bit seed",candidate>=0) { action="seed:"+to_str(candidate) }
   if _button("regenerate","Next","R: generate the next seed") { action="regenerate" }
   if _button("reset_seed","Reset","Restore the original seed") { action="reset_seed" }
   if candidate<0 { gui.text_colored("Invalid seed","warn") }
   if wide { gui.end_columns() }
   def dict world=s.get("terrain",{})
   def int exposed=int(world.get("faces",0))
   def int quads=int(world.get("quads",0))
   def int reduction=exposed>0 ? int(100.0*(1.0-float(quads)/float(exposed))) : 0
   def str status=to_str(world.get("occupied",0))+" voxels  |  "+to_str(quads)+" quads  |  "+to_str(reduction)+"% merged"
   gui.text_colored(status,"text_dim")
   gui.tooltip(to_str(exposed)+" exposed unit faces; "+to_str(world.get("triangles",0))+" triangles; "+str.to_fixed(float(world.get("build_ms",0.0)),1)+" ms generation")
   action
}

fn _header(dict s,f64 width,f64 opening) {
   def f64 z=gui.scale()
   if opening<96.0*z { return }
   def int mode=int(s.get("mode",DESTRUCTION))
   def str title=mode==TERRAIN ? "Landscape" : mode==FOLIAGE ? "Foliage" : "Destruction"
   def str subtitle=mode==TERRAIN ? "Seeded voxel diorama" : mode==FOLIAGE ? "Procedural canopy" : "Rigid-body fracture chamber"
   def f64 x=18.0*z
   def f64 y=16.0*z
   _=gui.paint_rounded_rect(x,y,36.0*z,36.0*z,8.0*z,gui.theme_color("surface"))
   ;; An isometric voxel mark, drawn as native color triangles.
   def int top=gui.theme_color_u32("accent")
   def int left=gui.theme_color_u32("text_dim")
   def int right=gui.theme_color_u32("text_faint")
   def f64 a=x+18.0*z
   def f64 b=y+7.0*z
   _=gui.paint_triangles([a,b,top,a+11.0*z,b+6.0*z,top,a,b+12.0*z,top,
         a,b,top,a,b+12.0*z,top,a-11.0*z,b+6.0*z,top,
         a-11.0*z,b+6.0*z,left,a,b+12.0*z,left,a,b+23.0*z,left,
         a-11.0*z,b+6.0*z,left,a,b+23.0*z,left,a-11.0*z,b+17.0*z,left,
         a,b+12.0*z,right,a+11.0*z,b+6.0*z,right,a+11.0*z,b+17.0*z,right,
         a,b+12.0*z,right,a+11.0*z,b+17.0*z,right,a,b+23.0*z,right])
   _=gui.paint_text(x+46.0*z,y+1.0*z,"Voxel Lab / "+title,gui.theme_color("text"))
   _=gui.paint_text(x+46.0*z,y+21.0*z,subtitle,gui.theme_color("text_dim"),true)
   if width>=690.0*z {
      def str renderer=gfx.get_active_backend()==int(gfx.BACKEND_GL) ? "OpenGL" : gfx.get_active_backend()==int(gfx.BACKEND_VK) ? "Vulkan" : "Preview"
      def int fragments=mode==DESTRUCTION ? _fragments(s.get("bridge",{})) : 0
      def str count=mode==TERRAIN ? to_str(s.get("terrain",{}).get("triangles",0))+" triangles" : mode==FOLIAGE ? to_str(s.get("tree",{}).get("triangles",0))+" triangles" : to_str(fragments)+(fragments==1 ? " live fragment" : " live fragments")
      def f64 rx=width-188.0*z
      _=gui.paint_rounded_rect(rx,y,170.0*z,42.0*z,8.0*z,gui.theme_color("window"))
      _=gui.paint_text(rx+12.0*z,y+4.0*z,renderer,gui.theme_color("accent"),true)
      _=gui.paint_text(rx+12.0*z,y+22.0*z,count,gui.theme_color("text_dim"),true)
   }
}

fn controls(dict s,f64 width,f64 height,int font) str {
   "Draw only the active scene's controls and return one explicit action."
   gfx.set_ortho_2d(0.0,width,height,0.0)
   def z=gui.scale()
   def h=panel_height(s,width,height)
   def wide=_wide(width)
   mut str action=""
   gui.begin_frame(0,font,width,height)
   def int mode=int(s.get("mode",DESTRUCTION))
   _header(s,width,height-h)
   def f64 margin=min(16.0*z,width*0.025)
   def f64 deck_w=width-2.0*margin
   def f64 deck_h=max(1.0,h-margin)
   _=gui.paint_rounded_rect(margin,height-h,deck_w,deck_h,12.0*z,gui.theme_color("border"))
   _=gui.paint_rounded_rect(margin+1.0,height-h+1.0,deck_w-2.0,deck_h-2.0,11.0*z,gui.theme_color("window"))
   if gui.begin_window("voxel_workspace","Voxel workspace",margin,height-h,deck_w,deck_h,{"pinned":true,"flat":true,"titlebar":false,"closable":false,"collapsible":false,"resizable":false,"movable":false,"scrollable":true}) {
      gui.layout_row([0.0,wide ? 94.0*z : 60.0*z,wide ? 84.0*z : 58.0*z],6.0*z)
      def next=gui.tab_strip("mode",wide ? ["Destruction  1","Foliage  2","Landscape  3"] : ["Break","Trees","Land"],mode,0.0,32.0*z)
      if next!=mode { action=next==TERRAIN ? "terrain" : next==FOLIAGE ? "foliage" : "destruction" }
      if _button("projection",camera(s).get("ortho",false) ? "Ortho" : "Persp","O: switch between orthographic and perspective views",true,camera(s).get("ortho",false)) { action="projection" }
      if _button("frame",wide ? "Frame [F]" : "Frame","F / Home: restore this scene's initial camera") { action="camera_reset" }
      gui.spacing(1.0)
      def scene_action=mode==TERRAIN ? _terrain_controls(s,wide) : mode==DESTRUCTION ? _destruction(s,wide) : _foliage(s,wide)
      if action=="" { action=scene_action }
      gui.spacing(1.0)
      gui.text_colored(wide ? "Orbit: RMB/MMB     Zoom: scroll     View: O     Frame: F     Labs: 1-3" : "RMB/MMB orbit   Scroll zoom   F frame","text_faint")
   }
   gui.end_window()
   gui.end_frame()
   action
}

;; Rendering, capture regression and input loop.
fn _magnitude(f64 x) f64 { x<0.0 ? -x : x }

fn frame(dict s,f64 width,f64 height,str capture="",bool overlay=false,int font=0) dict {
   "Prepare and submit the active scene; captures omit UI for deterministic regression images."
   def int n=prepare(s)
   assert(n>0,"prepare voxel geometry")
   def bool canopy=int(s.get("mode"))==FOLIAGE
   def bool terrain=int(s.get("mode"))==TERRAIN
   if overlay && !terrain { _=_display(s,int(s.get("mode"))) }
   ;; Keep the original clear colors and full camera for the deterministic
   ;; geometry-only captures. Interactive chrome and canvas share one theme.
   assert(gfx.begin_frame_clear(overlay ? gui.theme_color("bg_canvas") : terrain ? 0xff292623 : canopy ? 0xff171b24 : 0xff211b16),"begin voxel frame")
   def visible=overlay ? max(1.0,height-panel_height(s,width,height)) : 0.0
   assert(draw(s,width,height,visible),"draw active voxel scene")
   def action=overlay ? controls(s,width,height,font) : ""
   if capture.len>0 { gfx.request_frame_capture() }
   assert(gfx.end_frame(),"submit voxel frame")
   mut hash=""
   if capture.len>0 {
      if !canopy && !terrain && !overlay && gfx.get_active_backend()==int(gfx.BACKEND_VK) {
         assert(int(vk.frame_stats().get("triangles",0))==int(n/3),"native triangle submission")
      }
      assert(gfx.snapshot(capture),"save native framebuffer")
      hash=dump.framebuffer_hash_line()
   }
   {"action":action,"hash":hash}
}

fn _capture_bridge(dict s,str capture) {
   def bridge=s.get("bridge")
   def ptr w=bridge.get("world",0)
   def ptr p=bridge.get("scene",0)
   assert(st.body_count(w)==15,"one resident bridge, one floor")
   def before_image=frame(s,800.0,560.0,capture+"-before.png").get("hash")
   assert(scene.face_count(p)==80+46,"exposed faces only")
   def old_bounce=scene.floor_bounce(p)
   assert(old_bounce>0.0,"lit fragments reflect onto the floor")
   def old=scene.root(p,0)
   assert(command(s,"cut"),"cut bridge")
   for i in range(72) { assert(step(s),"advance fragments") }
   def split_image=frame(s,800.0,560.0,capture+"-split.png").get("hash")
   assert(scene.face_count(p)==80+44,"cut exposes fragment faces")
   def bounce=scene.floor_bounce(p)
   assert(bounce>0.0 && _magnitude(bounce-old_bounce)>0.001,"indirect light changes with destruction")
   assert(command(s,"gi"),"disable indirect")
   def direct_image=frame(s,800.0,560.0,capture+"-direct.png").get("hash")
   assert(before_image.len>0 && before_image!=split_image && split_image!=direct_image,"rendered destruction and indirect light")
   assert(scene.floor_bounce(p)==0.0,"indirect switch")
   def a=scene.root(p,0,0)
   def b=scene.root(p,0,1)
   def ra=st.resolve(w,a)
   def rb=st.resolve(w,b)
   def xa,xb=read_f(w,ra),read_f(w,rb)
   def va,vb=read_f(w,ra+3),read_f(w,rb+3)
   assert(_magnitude(xa-xb)>4.0,"real independent movement")
   assert(command(s,"gi") && command(s,"far"),"stream far")
   assert(!scene.resident(p,0) && scene.resident(p,1) && !st.resolve(w,old),"old colliders unloaded")
   def far_image=frame(s,800.0,560.0,capture+"-far.png").get("hash")
   assert(far_image!=before_image && far_image!=split_image,"rendered distant chunk")
   assert(command(s,"near"),"stream back")
   assert(scene.resident(p,0) && !scene.resident(p,1) && st.body_count(w)==15,"bounded restored residency")
   def u=scene.root(p,0,0)
   def v=scene.root(p,0,1)
   def ru=st.resolve(w,u)
   def rv=st.resolve(w,v)
   assert(u && v && !scene.root(p,0,2),"restore both fragments")
   assert(vox.cell_count(w,u)+vox.cell_count(w,v)==12,"removed voxel stays absent")
   assert(!vox.cell_handle(w,u,2,1,0) && !vox.cell_handle(w,v,2,1,0),"removed collider remains absent")
   def ux,vx=read_f(w,ru),read_f(w,rv)
   if _magnitude(ux-xa)<1e-8 {
      assert(_magnitude(vx-xb)<1e-8 && _magnitude(read_f(w,ru+3)-va)<1e-8 && _magnitude(read_f(w,rv+3)-vb)<1e-8,"restore transforms and motion")
   } else {
      assert(_magnitude(ux-xb)<1e-8 && _magnitude(vx-xa)<1e-8 && _magnitude(read_f(w,ru+3)-vb)<1e-8 && _magnitude(read_f(w,rv+3)-va)<1e-8,"restore transforms and motion")
   }
   def restored_image=frame(s,800.0,560.0,capture+"-restored.png").get("hash")
   assert(restored_image==split_image,"pixel-identical restored fragment scene")
   assert(_magnitude(scene.floor_bounce(p)-bounce)<1e-8,"restored indirect lighting")
   print("VOXEL-SCENE-OK",old_bounce,bounce,scene.face_count(p),st.body_count(w))
}

fn _capture_foliage(dict s,str capture) {
   _=frame(s,640.0,480.0,capture)
   def tree=s.get("tree")
   print("FOLIAGE-RENDER-OK seed="+to_str(s.get("seed"))+" cells="+to_str(tree.get("occupied",0))+" faces="+to_str(tree.get("faces",0)))
}

fn _key_action(dict s,int key) str {
   if key==win.KEY_1 { return "destruction" }
   if key==win.KEY_2 { return "foliage" }
   if key==win.KEY_3 { return "terrain" }
   if key==win.KEY_O { return "projection" }
   if key==win.KEY_F || key==win.KEY_HOME { return "camera_reset" }
   if int(s.get("mode"))!=DESTRUCTION { return key==win.KEY_R ? "regenerate" : "" }
   match key {
      win.KEY_SPACE -> { return "cut" }
      win.KEY_B -> { return "shatter" }
      win.KEY_H -> { return "gravity" }
      win.KEY_I -> { return "impact" }
      win.KEY_T -> { return "slow" }
      win.KEY_LEFT -> { return "near" }
      win.KEY_RIGHT -> { return "far" }
      win.KEY_G -> { return "gi" }
      win.KEY_R -> { return "reset" }
      win.KEY_P -> { return "toggle_pause" }
      win.KEY_PERIOD -> { return "step" }
      _ -> {}
   }
   ""
}

fn input_state() dict {
   {"orbit_button":-1,"x":0.0,"y":0.0,"close":false}
}

fn apply_action(dict s,str action) bool {
   ;; The seed field edits a draft. Only its Apply action regenerates mesh
   ;; data. Never make a keystroke or an invalid draft destructive.
   if str.startswith(action,"seed:") {
      def parts=str.split(action,":")
      if parts.len!=2 { return false }
      def raw=to_str(parts[1])
      def seed=int(str.atof(raw))
      if raw!=to_str(seed) || seed<SEED_MIN || seed>SEED_MAX { return false }
      return command(s,"regenerate",seed)
   }
   if str.startswith(action,"biome:") {
      def parts=str.split(action,":")
      if parts.len!=2 { return false }
      def str raw=to_str(parts[1])
      if raw!="0" && raw!="1" && raw!="2" { return false }
      return command(s,"biome",int(str.atof(raw)))
   }
   action!="" && command(s,action)
}

fn _viewport_hit(dict s,f64 x,f64 y,f64 width,f64 height) bool {
   x>=0.0 && x<width && y>=0.0 && y<height-panel_height(s,width,height) && !gui.hit_test(x,y)
}

fn route_event(dict s,dict input,int typ,dict data,f64 width,f64 height,f64 pixel_x=1.0,f64 pixel_y=1.0) bool {
   "Own camera gestures only when they start in the scene. The GUI receives all other input."
   if typ==win.EVENT_FOCUS_OUT || typ==win.EVENT_MOUSE_LEAVE || typ==win.EVENT_WINDOW_RESIZED || typ==win.EVENT_SCALE_UPDATED {
      input["orbit_button"]=-1
      return false
   }
   def x=float(data.get("x",float(input.get("x"))/max(0.01,pixel_x)))*pixel_x
   def y=float(data.get("y",float(input.get("y"))/max(0.01,pixel_y)))*pixel_y
   def int owner=int(input.get("orbit_button",-1))
   if typ==win.EVENT_MOUSE_BUTTON_RELEASED && owner>=0 && int(data.get("button",-1))==owner {
      input["orbit_button"]=-1
      return true
   }
   if typ==win.EVENT_MOUSE_POS_CHANGED {
      if owner>=0 && !data.get("relative",false) {
         ;; A fixed rotation per logical pixel keeps high-DPI gestures predictable.
         def scale=max(0.75,gui.scale())
         _=orbit(s,(x-float(input.get("x")))*0.008/scale,(float(input.get("y"))-y)*0.008/scale)
      }
      input["x"]=x
      input["y"]=y
      return owner>=0
   }
   def viewport=_viewport_hit(s,x,y,width,height)
   def gui_busy=gui.any_popup_open() || gui.editing_text() || gui.active_id()!="" || gui.drag_active()
   if typ==win.EVENT_MOUSE_BUTTON_PRESSED {
      input["x"]=x
      input["y"]=y
      if owner>=0 { return true }
      if !viewport || gui_busy { return false }
      def button=int(data.get("button",-1))
      if button==1 || button==2 {
         gui.clear_focus(true)
         input["orbit_button"]=button
         return true
      }
      if button==0 { gui.clear_focus(true) }
      return false
   }
   if typ==win.EVENT_MOUSE_SCROLL {
      if owner<0 && viewport && !gui_busy {
         def dy=max(-12.0,min(12.0,float(data.get("dy",0.0))))
         if dy!=0.0 { _=zoom(s,pow(1.12,-dy)) }
         return true
      }
      return owner>=0
   }
   if typ==win.EVENT_KEY_PRESSED {
      def code=int(data.get("key",0))
      if int(data.get("action",1))!=1 { return owner>=0 }
      if code==win.KEY_ESCAPE {
         if owner>=0 { input["orbit_button"]=-1 return true }
         if gui_busy { return false }
         input["close"]=true
         return true
      }
      if owner>=0 { return true }
      if gui_busy || (int(data.get("mod",0))&(win.MOD_CONTROL|win.MOD_ALT|win.MOD_SUPER))!=0 { return false }
      ;; Keyboard navigation and Space activation of a focused control have
      ;; priority over scene shortcuts. Clicking the scene releases that focus.
      if gui.focused_id()!="" && (code==win.KEY_SPACE || code==win.KEY_LEFT || code==win.KEY_RIGHT || code==win.KEY_HOME) { return false }
      def action=_key_action(s,code)
      if action!="" { _=apply_action(s,action) return true }
   }
   false
}

fn _interactive(dict s,any window,int width,int height) {
   def snapshot=common.env_trim("NY_VOXEL_SNAPSHOT")
   def limit=common.env_int_clamped("NY_VOXEL_FRAMES",snapshot!="" ? 4 : 0,snapshot!="" ? 1 : 0,1000000)
   def timeout=runtime.timeout_ns(0)
   def start=ticks()
   def fonts=["etc/assets/fonts/jetbrains.ttf","etc/assets/fonts/maplemono.ttf"]
   mut list active_fonts=[]
   mut f64 scale=0.0
   mut str pending=""
   mut int shown=0
   mut int previous=ticks()
   mut f64 accumulator=0.0
   def input=input_state()
   win.set_exit_key(window,win.KEY_NULL)
   gui.reset_state()
   gui.set_enabled(true)
   gui.set_dense(false)
   _workspace_palette()
   while !gfx.window_should_close(window) && (limit==0 || shown<limit) {
      if pending.len>0 { _=apply_action(s,pending) pending="" }
      _=win.poll_events()
      def fb=gfx.framebuffer_size_f64(float(width),float(height))
      def sw=max(1.0,float(fb[0]))
      def sh=max(1.0,float(fb[1]))
      def dpi=app.app_dpi_scale_from_env_or_metrics(win.get_window_content_scale(window).get(0,1.0),sh)
      def target=app.app_effective_scale(dpi,app.app_preferred_zoom())
      if target!=scale {
         def pair=runtime.studio_fonts(fonts,target)
         if pair.len==2 {
            _=runtime.retire_fonts(active_fonts,pair)
            active_fonts=pair
            scale=target
            gui.set_scale(scale)
            gui.set_fonts(int(pair[0]),int(pair[0]),int(pair[1]))
         }
      }
      def logical=win.size(window)
      def px=sw/max(1.0,float(logical.get(0,sw)))
      def py=sh/max(1.0,float(logical.get(1,sh)))
      mut e=win.check_event(window)
      while !is_nil(e) && !(is_int(e) && int(e)==0) {
         def typ=win.event_type(e)
         def data=win.event_data(e)
         if !route_event(s,input,typ,data,sw,sh,px,py) { _=gui.feed_event(typ,data) }
         e=win.check_event(window)
      }
      if input.get("close",false) { break }
      gui.prepare_input(window,sw,sh)
      ;; Physics uses a real 60 Hz clock, not the presentation rate. Bound
      ;; catch-up after a stall; paused and hidden scenes accrue no debt.
      def now=ticks()
      def elapsed=max(0.0,min(0.1,float(now-previous)/1000000000.0))
      previous=now
      def dict live_bridge=s.get("bridge",{})
      def bool slow=bool(live_bridge.get("slow",false))
      if int(s.get("mode"))==DESTRUCTION && !live_bridge.get("paused",false) {
         accumulator=min(0.1,accumulator+elapsed*(slow ? 0.25 : 1.0))
         while accumulator>=1.0/60.0 {
            assert(step(s),"simulate active voxel scene")
            accumulator-=1.0/60.0
         }
      } else { accumulator=0.0 }
      def result=frame(s,sw,sh,snapshot!="" && limit>0 && shown+1==limit ? snapshot : "",true,int(active_fonts.get(0,0)))
      pending=to_str(result.get("action",""))
      shown+=1
      runtime.close_on_timeout(window,start,timeout)
   }
   gui.set_fonts(0,0,0)
   _=runtime.retire_fonts(active_fonts,[])
}

fn run() int {
   "Launch the single interactive voxel workspace."
   def args=cli.args()
   def first=to_str(args.get(1,""))=="--" ? 2 : 1
   if args.contains("--help") || args.contains("-h") {
      print("voxel [destruction|foliage|terrain]    1/2/3 switch scenes, Escape closes")
      print("Camera: RMB/MMB drag orbit, wheel zoom, O projection, F/Home frame")
      print("Destruction: Space release, B break supports, Left/Right chambers, G indirect")
      print("P play/pause, . step, R reset, H gravity, I impact, T quarter-speed")
      print("Foliage: R regenerate; enter an exact seed or reset in the workspace")
      print("Landscape: Alpine, Mesa, Atoll; exact seeds, greedy meshing and ambient occlusion")
      print("Renderer: --vk (default) or --gl")
      print("NY_VOXEL_CAPTURE=<prefix> | NY_FOLIAGE_CAPTURE=<png> for deterministic captures")
      print("NY_VOXEL_SNAPSHOT=<png> with NY_VOXEL_FRAMES=N captures the interactive workspace")
      return 0
   }
   mut int mode=DESTRUCTION
   mut int biome=0
   mut int seed=INITIAL_SEED
   mut int backend=common.env_truthy("NY_VOXEL_GL") ? gfx.BACKEND_GL : gfx.BACKEND_VK
   def requested=common.env_lower("NY_UI_RENDER_BACKEND")
   if requested=="gl" || requested=="opengl" { backend=gfx.BACKEND_GL }
   elif requested=="vk" || requested=="vulkan" { backend=gfx.BACKEND_VK }
   elif requested=="mock" || requested=="cpu" || requested=="software" {
      eprint("Voxel geometry requires Vulkan or OpenGL") return 2
   }
   for i in range(first,args.len) {
      def option=to_str(args[i])
      match option {
         "foliage" -> { mode=FOLIAGE }
         "destruction" -> { mode=DESTRUCTION }
         "terrain", "landscape", "alpine" -> { mode=TERRAIN biome=0 }
         "mesa" -> { mode=TERRAIN biome=1 }
         "atoll" -> { mode=TERRAIN biome=2 }
         "-vk", "--vk", "-vulkan", "--vulkan" -> { backend=gfx.BACKEND_VK }
         "-gl", "--gl", "-opengl", "--opengl" -> { backend=gfx.BACKEND_GL }
         "--" -> {}
         _ -> {
            if str.startswith(option,"--seed=") {
               seed=_seed_value(str.str_slice(option,7,option.len))
               if seed<0 { eprint("Invalid unsigned 32-bit seed") return 2 }
            } else { eprint("Unknown voxel option: "+option+" (use --help)") return 2 }
         }
      }
   }
   def bridge_capture=common.env_trim("NY_VOXEL_CAPTURE")
   def canopy_capture=common.env_trim("NY_FOLIAGE_CAPTURE")
   if bridge_capture.len>0 && canopy_capture.len>0 {
      eprint("Select one capture: NY_VOXEL_CAPTURE or NY_FOLIAGE_CAPTURE")
      return 2
   }
   if bridge_capture.len>0 { mode=DESTRUCTION }
   elif canopy_capture.len>0 { mode=FOLIAGE backend=gfx.BACKEND_VK }
   def capturing=bridge_capture.len>0 || canopy_capture.len>0
   def int default_w=capturing ? mode==FOLIAGE ? 640 : 800 : 1120
   def int default_h=capturing ? mode==FOLIAGE ? 480 : 560 : 720
   def extent=capturing ? [default_w,default_h] : app.app_window_extent_from_env(false,default_w,default_h)
   def width=int(extent[0])
   def height=int(extent[1])
   assert(gfx.set_backend_type(backend),"voxel renderer backend")
   def config=capturing ? {"msaa":1,"vsync":false,"filter_linear":false} : app.app_startup_render_config(1,true,false)
   def window=gfx.init_window(width,height,"Nytrix Voxel",0,bool(config.get("vsync")),bool(config.get("filter_linear")),int(config.get("msaa")))
   assert(window && gfx.get_active_backend()==int(backend),"native renderer")
   def s=create(mode,seed,true,biome,!capturing)
   if bridge_capture.len>0 { _capture_bridge(s,bridge_capture) }
   elif canopy_capture.len>0 { _capture_foliage(s,canopy_capture) }
   else { _interactive(s,window,width,height) }
   assert(release(s),"release voxel scenes")
   gfx.shutdown()
   0
}

#main { exit(run()) }
