#!/usr/bin/env ny
;; Keywords: voxel procedural terrain foliage physics renderer demo
;; River Crossing: a single interactive, native voxel diorama.
module labs.voxel(create,release,command,camera,input_state,route_event,controls,frame,camera_matrices,grid,fragments,step_world,prepare_world,NX,NY,NZ,SEED,run)
use core
use core.os as os
use core.os.args as cli
use core.common as common
use core.str as str
use core.math (sin,cos,min,max,clamp,pow,fmod,sqrt,abs,TAU)
use core.os.render as gfx
use core.os.render.window as win
use core.os.render.window.consts as k
use core.os.render.viewer.geometry.matrix as mat
use core.math.physics.storage as st
use core.math.physics.solver as solver
use core.math.physics.bvh (read_f,write_f)
use core.os.render.viewer.voxel.meshing as surface
use core.os.render.viewer.voxel.scene as scene
use core.os.render.viewer.toolkit.gui as gui
use core.os.render.viewer.host.app as app
use core.os.render.viewer.host.runtime as runtime

;; River Crossing: authored materials, terrain, foliage and physical bridge.
def int NX=48
def int NY=24
def int NZ=40
def int SEED=24681357
def f64 CELL=0.5
def int BX=18
def int BZ=23
def int BNX=12
def int BNY=3
def int BNZ=4
def int SEAM=5

;; Author colors in ordinary RGB; the native voxel mesher stores ABGR.
fn _rgb(int c) int { 0xff000000|((c&255)<<16)|(c&0xff00)|((c>>16)&255) }

fn _material_colors() list {
   [0,_rgb(0x50595a),_rgb(0xa18b70),_rgb(0x97ba79),_rgb(0x87aa6c),_rgb(0xd6c6a5),
      _rgb(0x4c9fbd),_rgb(0x79c1cd),_rgb(0x87664a),_rgb(0x39634d),_rgb(0x54875a),
      _rgb(0x8db56f),_rgb(0xf1dfbc),_rgb(0xad674c),_rgb(0x365966),_rgb(0xa9a99e),
      _rgb(0xbde2e2),_rgb(0xc5a17a),_rgb(0xc7865b),_rgb(0x866044),_rgb(0xe4c36e),_rgb(0xbdb68d),
      _rgb(0x7d9d65),_rgb(0x708e5b),_rgb(0xb2a58b),_rgb(0x9e9877)]
}

fn _hash(int seed,int x,int z,int salt) int {
   mut int v=(seed^(x*73856093)^(z*19349663)^(salt*83492791))&0xffffffff
   v=(v^(v>>13))*1274126177
   (v^(v>>16))&0x7fffffff
}

fn _at(int x,int y,int z) int { x+NX*(y+NY*z) }
fn _put(ptr p,int x,int y,int z,int kind,bool empty=false) {
   if x<0 || y<0 || z<0 || x>=NX || y>=NY || z>=NZ { return }
   def int i=_at(x,y,z)
   if !empty || load8(p,i)==0 { store8(p,kind,i) }
}

fn _river(int seed,int z) int {
   ;; Keep the crossing straight and its bank colliders exact.
   if z>=17 && z<=31 { return 24 }
   def f64 t=float(z<17 ? 17-z : z-31)
   24+int(4.0*sin(t*0.20+float(seed%31)*0.08)*float(min(1.0,t/5.0)))
}

fn _height(int seed,int x,int z) int {
   def int distance=abs(x-_river(seed,z))
   if x>=_river(seed,z)-4 && x<_river(seed,z)+4 { return 0 }
   ;; Flat banks at the crossing and a clear, quiet cottage garden.
   if z>=17 && z<=31 || (x>=4 && x<=17 && z>=6 && z<=23) { return 3 }
   def f64 dx=(float(x)-37.0-float(seed%5)*0.5)/13.0
   def f64 dz=(float(z)-9.0)/16.0
   def f64 hill=max(0.0,1.0-sqrt(dx*dx+dz*dz))
   def f64 left=max(0.0,1.0-sqrt(pow2((float(x)-7.0)/12.0)+pow2((float(z)-4.0)/10.0)))
   def f64 taper=min(1.0,float(z<17 ? 17-z : z-31)/5.0)
   int(3.0+taper*float(min(1.0,float(max(0,distance-4))*0.25))*(hill*9.0+left*4.0))
}

fn pow2(f64 x) f64 { x*x }

fn _spruce(ptr p,int seed,int x,int y,int z,bool small=false) {
   def int height=(small ? 5 : 8)+_hash(seed,x,z,19)%(small ? 2 : 4)
   for level in range(1,height-1) { _put(p,x,y+level,z,8,true) }
   for level in range(3,height+1) {
      def int remaining=height-level
      def int radius=remaining>=4 && !small ? (remaining%3==0 ? 1 : 2) : remaining>=1 ? 1 : 0
      for dz in range(-radius,radius+1) {
         for dx in range(-radius,radius+1) {
            if int(abs(dx))+int(abs(dz))<=radius+1 {
               def int kind=remaining<=1 ? 11 : level%3==0 ? 9 : 10
               _put(p,x+dx,y+level,z+dz,kind)
            }
         }
      }
   }
}

fn _cottage(ptr p) {
   ;; One small gabled shelter, with readable windows, door and eaves.
   for z in range(9,15) {
      for x in range(7,14) {
         _put(p,x,4,z,15)
         for y in range(5,9) {
            if x==7 || x==13 || z==9 || z==14 {
               def bool door=z==14 && x==10 && y<=7
               def bool window=(z==14 && (x==8 || x==12) && y==7) ||
                  (x==13 && (z==11 || z==12) && y==7)
               _put(p,x,y,z,door ? 19 : window ? 14 : 12)
            }
         }
      }
   }
   for z in range(8,16) {
      for x in range(6,15) {
         def int level=9+int(min(x-6,14-x))
         _put(p,x,level,z,x==10 || z==8 || z==15 ? 18 : 13)
         if (z==9 || z==14) && x>=7 && x<=13 {
            for y in range(9,level) { _put(p,x,y,z,12) }
         }
      }
   }
   for y in range(11,15) { _put(p,8,y,10,y==14 ? 1 : 15) }
   _put(p,10,4,15,17)
}

fn _ground_shadows(ptr p,int seed) {
   ;; Bake directional shadows from the actual occupied cells, using the
   ;; same sun direction as the bridge renderer. Keep the shadowed materials
   ;; separate from geometry so the generic greedy mesher stays unchanged.
   for z in range(NZ) {
      for x in range(NX) {
         def int y=_height(seed,x,z)
         def int kind=int(load8(p,_at(x,y,z)))
         def int shade=kind==3 ? 22 : kind==4 ? 23 : kind==5 ? 24 : kind==21 ? 25 : 0
         if shade==0 || surface.cell(p,NX,NY,NZ,x,y+1,z)!=0 { continue }
         for i in range(1,13) {
            if surface.cell(p,NX,NY,NZ,x-int(float(i)*0.8+0.5),y+i,z+int(float(i)*0.37+0.5))!=0 {
               _put(p,x,y,z,shade)
               break
            }
         }
      }
   }
}

fn grid(int seed=SEED) ptr {
   "Owned solid-cell world. Seed only; no model storage."
   if seed<0 || seed>4294967295 { return 0 }
   def ptr p=zalloc(NX*NY*NZ)
   if !p { return 0 }
   for z in range(NZ) {
      def int center=_river(seed,z)
      for x in range(NX) {
         def int h=_height(seed,x,z)
         def bool path=(z>=BZ && z<BZ+BNZ && (x<BX || x>=BX+BNX) && x>4 && x<43) ||
            (x>=9 && x<=11 && z>=15 && z<BZ)
         for y in range(h+1) {
            def int kind=y==0 ? 1 : y<h ? 2 : h<3 ? 1 : path ? 5 : (x==center-5 || x==center+4) ? 21 : _hash(seed,x/3,z/3,1)%5==0 ? 4 : 3
            _put(p,x,y,z,kind)
         }
         if h==0 {
            _put(p,x,1,z,6)
            def bool shallow=x==center-4 || x==center+3
            def bool glint=!shallow && (z==5 || z==18 || z==34) && x>=center-1 && x<=center+1
            _put(p,x,2,z,shallow ? 7 : glint ? 16 : 6)
         }
      }
   }
   _cottage(p)
   ;; Spaced groves frame the clearing, leaving the footbridge and path open.
   def list grove=[[3,7],[5,18],[15,5],[18,10],[4,32],[12,35],
      [34,5],[40,9],[32,12],[44,16],[38,16],[44,34],[34,36]]
   for loc in grove {
      def list pos=loc
      def int x=int(pos[0])
      def int z=int(pos[1])
      _spruce(p,seed,x,_height(seed,x,z),z,z>30)
   }
   ;; Small stone banks and a few low rocks, not random visual noise.
   for loc in [[17,15],[29,14],[18,32],[30,33],[43,26]] {
      def list pos=loc
      def int x=int(pos[0])
      def int z=int(pos[1])
      def int y=_height(seed,x,z)+1
      _put(p,x,y,z,15,true)
      _put(p,x+1,y,z,15,true)
      _put(p,x,y+1,z,15,true)
   }
   ;; A little garden beside the cottage and a few sheltered meadow flowers.
   for loc in [[6,15],[6,16],[14,15],[14,16],[15,15],[7,28],[8,29],[39,30]] {
      def list pos=loc
      def int x=int(pos[0]),z=int(pos[1])
      _put(p,x,_height(seed,x,z)+1,z,20,true)
   }
   _ground_shadows(p,seed)
   p
}

fn _release_bridge(dict b) {
   if b.get("scene",0) { scene.release(b["scene"]) }
   if b.get("world",0) { st.destroy(b["world"]) }
   b["scene"]=0
   b["world"]=0
}

fn _bridge() dict {
   def ptr w=st.create(224)
   if !w { return {} }
   ;; These are real colliders matching the flat bank and riverbed in the
   ;; crossing corridor; the distant hillside is static scenery.
   def f64 z=(float(BZ)+float(BNZ)*0.5)*CELL-10.0
   if !st.add_body(w,st.STATIC,st.BOX,-7.0,-0.75,z,5.0,0.75,3.0) ||
      !st.add_body(w,st.STATIC,st.BOX,7.0,-0.75,z,5.0,0.75,3.0) ||
      !st.add_body(w,st.STATIC,st.BOX,0.0,-1.75,z,2.0,0.25,3.0) {
      st.destroy(w)
      return {}
   }
   def ptr p=scene.create(w,1,1,100,256)
   if !p { st.destroy(w) return {} }
   def ptr cells=zalloc(BNX*BNY*BNZ)
   if !cells { scene.release(p) st.destroy(w) return {} }
   defer { free(cells) }
   for x in range(BNX) {
      for dz in range(BNZ) {
         store8(cells,1,x+BNX*BNY*dz)
         if dz==0 || dz==BNZ-1 {
            store8(cells,1,x+BNX*(2+BNY*dz))
            if x==0 || x==3 || x==6 || x==9 || x==11 {
               store8(cells,1,x+BNX*(1+BNY*dz))
            }
         }
      }
   }
   if scene.register(p,cells,BNX*BNY*BNZ,BNX,BNY,BNZ,
      float(BX)*CELL-12.0,0.015,float(BZ)*CELL-10.0,CELL,_rgb(0xc5a17a),0.12)!=0 {
      scene.release(p) st.destroy(w) return {}
   }
   for dz in range(BNZ) {
      for y in range(BNY) {
         for x in range(BNX) {
            if load8(cells,x+BNX*(y+BNY*dz))!=0 {
               def int color=_rgb(y==0 ? (x%3==0 ? 0xcaa783 : 0xd4b68d) : y==1 ? 0x98714e : 0xcfa77a)
               _=scene.set_cell_color(p,0,x,y,dz,color)
            }
         }
      }
   }
   if scene.stream(p,0.0,0.0,z,12.0)!=1 {
      scene.release(p) st.destroy(w) return {}
   }
   def dict b=dict(6)
   b["world"]=w b["scene"]=p b["dirty"]=true b["vertices"]=0 b["broken"]=false b["ticks"]=0
   b
}

fn _create_world(int seed=SEED,bool static_gpu=true) dict {
   def ptr p=grid(seed)
   if !p { return {} }
   defer { free(p) }
   ;; This small editable scene uses a CPU vertex stream on GL. Vulkan can
   ;; keep the static terrain resident in its native mesh buffer.
   def bool resident=static_gpu && gfx.get_active_backend()!=int(gfx.BACKEND_GL)
   def dict land=surface.build(p,NX,NY,NZ,_material_colors(),true,true,resident,[-12.0,-2.0,-10.0],CELL)
   if land.len==0 { return {} }
   def dict bridge=_bridge()
   if bridge.len==0 { _=surface.release(land) return {} }
   def dict world=dict(4)
   world["seed"]=seed world["land"]=land world["bridge"]=bridge world["paused"]=false
   world
}

fn _restore_bridge(dict world) bool {
   def dict next=_bridge()
   if next.len==0 { return false }
   _release_bridge(world["bridge"])
   world["bridge"]=next
   world["paused"]=false
   true
}

fn fragments(dict world) int {
   def dict b=world.get("bridge",{})
   def ptr p=b.get("scene",0)
   if !p { return 0 }
   mut int n=0
   while scene.root(p,0,n)!=0 { n+=1 }
   n
}

fn _break_bridge(dict world) bool {
   def dict b=world["bridge"]
   if b["broken"] { return false }
   def ptr p=b["scene"]
   def ptr w=b["world"]
   ;; Saw through an actual cross-section: the deck boards and both
   ;; rails. No decorative explosion or replacement geometry.
   for dz in range(BNZ) {
      if scene.cut(p,0,SEAM,0,dz)<1 { _=_restore_bridge(world) return false }
   }
   for dz in [0,BNZ-1] {
      if scene.cut(p,0,SEAM,2,int(dz))<1 { _=_restore_bridge(world) return false }
   }
   if fragments(world)!=2 { _=_restore_bridge(world) return false }
   for i in range(2) {
      def int root=scene.root(p,0,i)
      def int row=st.resolve(w,root)
      def f64 sign=read_f(w,row)<0.0 ? -1.0 : 1.0
      def f64 inv=read_f(w,row+6)
      if inv>0.0 {
         _=solver.impulse(w,root,-sign*0.30/inv,0.14/inv,0.0)
         write_f(w,row+22,sign*1.1)
      }
   }
   b["broken"]=true
   b["dirty"]=true
   true
}

fn step_world(dict world,bool single=false) bool {
   def dict b=world["bridge"]
   if !b["broken"] || (!single && world["paused"]) { return true }
   if !solver.step(b["world"]) { return false }
   b["ticks"]=int(b["ticks"])+1
   b["dirty"]=true
   true
}

fn prepare_world(dict world,bool gpu=true) int {
   def dict b=world["bridge"]
   if b["dirty"] {
      ;; The authored terrain is the receiver; don't draw a second floor.
      def int n=scene.prepare(b["scene"],0.0,0.0,0.0,0,0,1.0,0xffa4aaa9,true,gpu)
      if n<=0 { return -1 }
      b["vertices"]=n
      b["dirty"]=false
   }
   int(b["vertices"])
}

fn _draw_world(dict world) bool {
   def dict land=world["land"]
   def dict bridge=world["bridge"]
   gfx.set_unlit(true)
   if !gfx.draw_mesh(land["mesh"]) { return false }
   scene.draw(bridge["scene"])
}

fn _release_world(dict world) bool {
   def dict b=world.get("bridge",{})
   if b.len>0 { _release_bridge(b) world["bridge"]={} }
   def dict land=world.get("land",{})
   if land.len>0 { _=surface.release(land) world["land"]={} }
   true
}

;; Application: camera, controls and native event loop.
def list FONTS=["/usr/share/fonts/TTF/Inter-Regular.ttf","/usr/share/fonts/truetype/inter/Inter-Regular.ttf","/usr/share/fonts/TTF/DejaVuSans.ttf","/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf","etc/assets/fonts/maplemono.ttf"]

fn _camera() dict {
   def dict c={"yaw":0.64,"pitch":0.63,"zoom":1.0}
   c["ortho"]=true
   c
}
fn camera(dict s) dict { s["camera"] }

fn create(int seed=SEED,bool gpu=true) dict {
   def dict world=_create_world(seed,gpu)
   if world.len==0 { return {} }
   def dict s=dict(4)
   s["world"]=world s["camera"]=_camera() s["gpu"]=gpu s["error"]=""
   s
}

fn release(dict s) bool {
   def dict world=s.get("world",{})
   if world.len>0 { _=_release_world(world) s["world"]={} }
   true
}

fn command(dict s,str action,any value=nil) bool {
   def dict world=s["world"]
   def dict bridge=world["bridge"]
   s["error"]=""
   match action {
      "bridge" -> {
         def bool ok=bridge["broken"] ? _restore_bridge(world) : _break_bridge(world)
         if !ok { s["error"]="Could not update bridge" }
         return ok
      }
      "restore" -> { return _restore_bridge(world) }
      "pause" -> { if !bridge["broken"] { return false } world["paused"]=!world["paused"] return true }
      "step" -> { return bool(bridge["broken"]) && bool(world["paused"]) && step_world(world,true) }
      "fit" -> { s["camera"]=_camera() return true }
      "projection" -> { def dict cam=camera(s) cam["ortho"]=!cam["ortho"] return true }
      "new" -> {
         if !is_nil(value) && !is_int(value) { return false }
         def int seed=is_nil(value) ? (int(world["seed"])+1)&0xffffffff : int(value)
         def dict next=_create_world(seed,bool(s["gpu"]))
         if next.len==0 { s["error"]="Could not generate world" return false }
         _=_release_world(world)
         s["world"]=next
         return true
      }
      _ -> {}
   }
   false
}

fn _orbit(dict s,f64 dx,f64 dy) {
   def dict c=camera(s)
   c["yaw"]=fmod(float(c["yaw"])+dx,TAU)
   c["pitch"]=clamp(float(c["pitch"])+dy,0.12,1.35)
}
fn _zoom(dict s,f64 factor) {
   def dict c=camera(s)
   c["zoom"]=clamp(float(c["zoom"])*factor,0.28,3.0)
}

fn _toolbar(f64 w,f64 h) list {
   def f64 z=gui.scale()
   if w<220.0*z || h<180.0*z { return [0.0,h,0.0,0.0] }
   def f64 width=min(w-24.0*z,480.0*z)
   def f64 height=(width<400.0*z ? 100.0 : 56.0)*z
   [(w-width)*0.5,max(0.0,h-height-18.0*z),width,height]
}

fn camera_matrices(dict s,f64 w,f64 h) list {
   if w<=0.0 || h<=0.0 { return [] }
   def dict c=camera(s)
   def f64 z=gui.scale()
   def list bar=_toolbar(w,h)
   def f64 top=min(64.0*z,h*0.16)
   def f64 bottom=min(h*0.30,h-float(bar[1])+26.0*z)
   def f64 opening=max(1.0,h-top-bottom)
   def f64 ratio=opening/h
   def f64 aspect=w/h
   def f64 scale=float(c["zoom"])
   def f64 half=float(max(11.9,17.0/(w/opening)))*scale
   def f64 distance=48.0*(c["ortho"] ? 1.0 : scale)
   def f64 yaw=float(c["yaw"]),pitch=float(c["pitch"])
   def f64 target=1.2
   def list view=mat.mat4_look_at_xyz(distance*cos(pitch)*sin(yaw),target+distance*sin(pitch),distance*cos(pitch)*cos(yaw),0.0,target,0.0,0.0,1.0,0.0)
   mut list p=[]
   if c["ortho"] {
      def f64 full=half/ratio
      def f64 offset=(bottom-top)/h*full
      p=mat.mat4_ortho(-full*aspect,full*aspect,-full-offset,full-offset,0.1,220.0)
   } else {
      ;; Same opening and aspect policy for the optional perspective view.
      p=mat.mat4_perspective(0.78,aspect,0.1,220.0)
      p[2]=float(p[2])*ratio
      p[7]=float(p[7])*ratio
      p[11]=(bottom-top)/h*float(p[13])
   }
   [p,view,mat.mat4_mul(p,view)]
}

fn _button(str id,str label,str hint,bool enabled=true) bool {
   gui.begin_disabled(!enabled)
   def bool used=gui.button(id,label,0.0,34.0*gui.scale())
   gui.end_disabled()
   gui.tooltip(hint)
   used && enabled
}

fn controls(dict s,f64 w,f64 h,int font=0) str {
   def f64 z=gui.scale()
   def list bar=_toolbar(w,h)
   def f64 x=float(bar[0]),y=float(bar[1]),bw=float(bar[2]),bh=float(bar[3])
   def dict world=s["world"]
   def dict bridge=world["bridge"]
   mut str action=""
   ;; Finish the depth-tested world before entering the independent 2D pass.
   ;; A projection change alone leaves Vulkan's mesh pipeline/material bound:
   ;; even opaque UI rectangles can then fail the scene's depth test.
   _=gfx.clear_depth()
   _=gfx.set_ortho_2d(0.0,w,h,0.0)
   _=gfx.reset_overlay_state()
   _=gfx.set_unlit(true)
   gui.begin_frame(0,font,w,h)
   def list canvas=gui.theme_color_alpha("bg_canvas",1.0)
   ;; Canvas-colored backing is unobtrusive at fit and protects text when
   ;; zooming or orbiting puts bright world geometry behind the overlay.
   _=gui.paint_rounded_rect(12.0*z,10.0*z,float(min(w-24.0*z,244.0*z)),52.0*z,10.0*z,canvas)
   _=gui.paint_text(22.0*z,19.0*z,"River crossing",gui.theme_color("text"))
   _=gui.paint_text(22.0*z,39.0*z,"Procedural voxel landscape",gui.theme_color("text_dim"),true)
   if w>=640.0*z {
      _=gui.paint_rounded_rect(w-198.0*z,10.0*z,186.0*z,52.0*z,10.0*z,canvas)
      _=gui.paint_centered_text([w-186.0*z,18.0*z,164.0*z,20.0*z],bridge["broken"] ? (world["paused"] ? "Bridge paused" : "Bridge broken") : "Bridge intact",gui.theme_color("text_dim"),true)
      _=gui.paint_centered_text([w-186.0*z,38.0*z,164.0*z,20.0*z],"Seed "+to_str(world["seed"]),gui.theme_color("text_faint"),true)
   }
   def str error=to_str(s.get("error",""))
   if error!="" { _=gui.paint_text(22.0*z,61.0*z,error,gui.theme_color("danger"),true) }
   if bw<=0.0 { gui.end_frame() return action }
   ;; Use the standard window and button styles. The opaque backing prevents
   ;; the theme's translucent window color from exposing bright scene pixels.
   _=gui.paint_rect(x,y,bw,bh,gui.theme_color_alpha("window",1.0))
   if gui.begin_window("river_controls","River crossing",x,y,bw,bh,{"pinned":true,"titlebar":false,"closable":false,"movable":false,"resizable":false,"scrollable":false}) {
      def bool compact=bw<400.0*z
      gui.layout_row(compact ? [0.0,0.0] : [0.37,0.20,0.26,0.0],6.0*z)
      if _button("bridge",bridge["broken"] ? "Restore bridge" : "Break bridge","Space: fracture the timber deck, or restore it") { action="bridge" }
      if _button("pause",world["paused"] ? "Play" : "Pause","P: pause or resume the real physics solver",bool(bridge["broken"])) { action="pause" }
      if compact { gui.layout_row([0.0,0.0],6.0*z) }
      if _button("new","New world","N: regenerate the landscape with the next seed") { action="new" }
      if _button("fit","Fit","F / Home: restore the overview camera") { action="fit" }
   }
   gui.end_window()
   if h>320.0*z {
      def f64 hint_w=float(min(w-24.0*z,284.0*z))
      _=gui.paint_rounded_rect((w-hint_w)*0.5,y-26.0*z,hint_w,22.0*z,8.0*z,canvas)
      gui.paint_centered_text([0.0,y-24.0*z,w,20.0*z],"Drag to orbit   /   Scroll to zoom",gui.theme_color("text_dim"),true)
   }
   gui.end_frame()
   action
}

fn frame(dict s,f64 w,f64 h,str capture="",int font=0) dict {
   def dict world=s["world"]
   assert(prepare_world(world)>0,"prepare live bridge")
   assert(gfx.begin_frame_clear(gui.theme_color("bg_canvas")),"begin river scene")
   def list m=camera_matrices(s,w,h)
   _=gfx.set_projection(m[0])
   _=gfx.set_view(m[1])
   _=gfx.set_model_matrix(mat.mat4_identity())
   _=gfx.set_view_proj(m[2])
   assert(_draw_world(world),"draw unified voxel world")
   def str action=controls(s,w,h,font)
   if capture!="" { gfx.request_frame_capture() }
   assert(gfx.end_frame(),"present world")
   if capture!="" { assert(gfx.snapshot(capture),"capture world") }
   {"action":action}
}

fn input_state() dict {
   def dict s=dict(4)
   s["button"]=-1 s["x"]=0.0 s["y"]=0.0 s["close"]=false
   s
}
fn _inside(f64 x,f64 y,list box) bool {
   x>=float(box[0]) && y>=float(box[1]) && x<float(box[0])+float(box[2]) && y<float(box[1])+float(box[3])
}
fn route_event(dict s,dict input,int typ,dict d,f64 w,f64 h,f64 px=1.0,f64 py=1.0) bool {
   if typ==int(k.EVENT_FOCUS_OUT) || typ==int(k.EVENT_MOUSE_LEAVE) || typ==int(k.EVENT_WINDOW_RESIZED) || typ==int(k.EVENT_SCALE_UPDATED) {
      input["button"]=-1
      return false
   }
   def f64 x=float(d.get("x",float(input["x"])/float(max(0.01,px))))*px
   def f64 y=float(d.get("y",float(input["y"])/float(max(0.01,py))))*py
   def int owner=int(input["button"])
   if typ==int(k.EVENT_MOUSE_BUTTON_RELEASED) && owner>=0 && int(d.get("button",-1))==owner { input["button"]=-1 return true }
   if typ==int(k.EVENT_MOUSE_POS_CHANGED) {
      if owner>=0 && !d.get("relative",false) {
         def f64 factor=0.007/float(max(0.75,gui.scale()))
         _orbit(s,(x-float(input["x"]))*factor,(float(input["y"])-y)*factor)
      }
      input["x"]=x input["y"]=y
      return owner>=0
   }
   def bool viewport=x>=0.0 && x<w && y>=0.0 && y<h && !_inside(x,y,_toolbar(w,h)) && !gui.hit_test(x,y)
   def bool busy=gui.any_popup_open() || gui.editing_text() || gui.active_id()!="" || gui.drag_active()
   if typ==int(k.EVENT_MOUSE_BUTTON_PRESSED) {
      if owner>=0 { return true }
      if !viewport || busy { return false }
      def int button=int(d.get("button",-1))
      if button>=0 && button<=2 { gui.clear_focus(true) input["x"]=x input["y"]=y input["button"]=button return true }
   }
   if typ==int(k.EVENT_MOUSE_SCROLL) && owner<0 && viewport && !busy {
      _zoom(s,pow(1.13,-clamp(float(d.get("dy",0.0)),-12.0,12.0)))
      return true
   }
   if typ==int(k.EVENT_KEY_PRESSED) && int(d.get("action",1))==1 {
      def int key=int(d.get("key",0))
      if key==int(k.KEY_ESCAPE) {
         if owner>=0 { input["button"]=-1 return true }
         if !busy { input["close"]=true return true }
      }
      if owner>=0 { return true }
      if busy || (int(d.get("mod",d.get("mods",0)))&(int(k.MOD_CONTROL)|int(k.MOD_ALT)|int(k.MOD_SUPER)))!=0 { return false }
      if key==int(k.KEY_SPACE) && gui.focused_id()!="" { return false }
      def str action=key==int(k.KEY_SPACE) ? "bridge" : key==int(k.KEY_R) ? "restore" : key==int(k.KEY_N) ? "new" : key==int(k.KEY_P) ? "pause" : key==int(k.KEY_F) || key==int(k.KEY_HOME) ? "fit" : key==int(k.KEY_O) ? "projection" : key==int(k.KEY_PERIOD) ? "step" : ""
      if action!="" { _=command(s,action) return true }
   }
   false
}

fn _seed(str raw) int {
   if raw.len<1 || raw.len>10 { return -1 }
   mut int n=0
   for i in range(raw.len) {
      def int digit=load8(raw,i)-48
      if digit<0 || digit>9 { return -1 }
      n=n*10+digit
   }
   n<=4294967295 ? n : -1
}

fn _interactive(dict s,any window,int width,int height) {
   def str snapshot=common.env_trim("NY_VOXEL_SNAPSHOT")
   def int limit=common.env_int_clamped("NY_VOXEL_FRAMES",snapshot!="" ? 4 : 0,snapshot!="" ? 1 : 0,1000000)
   def int start=ticks(),timeout=runtime.timeout_ns(0)
   mut int previous=ticks(),shown=0
   mut f64 accumulator=0.0,scale=0.0
   mut list fonts=[]
   mut str pending=""
   def dict input=input_state()
   win.set_exit_key(window,int(k.KEY_NULL))
   gui.reset_state()
   gui.set_enabled(true)
   gui.set_dense(false)
   while !gfx.window_should_close(window) && (limit==0 || shown<limit) {
      if pending!="" { _=command(s,pending) pending="" }
      _=win.poll_events()
      def list fb=gfx.framebuffer_size_f64(float(width),float(height))
      def f64 w=float(max(1.0,float(fb[0]))),h=float(max(1.0,float(fb[1])))
      def f64 dpi=app.app_dpi_scale_from_env_or_metrics(win.get_window_content_scale(window).get(0,1.0),h)
      def f64 target=app.app_effective_scale(dpi,app.app_preferred_zoom())
      if target!=scale {
         def list pair=runtime.studio_fonts(FONTS,target)
         if pair.len==2 { _=runtime.retire_fonts(fonts,pair) fonts=pair scale=target gui.set_scale(scale) gui.set_fonts(int(pair[0]),int(pair[0]),int(pair[1])) }
      }
      def list logical=win.size(window)
      def f64 px=w/float(max(1.0,float(logical[0]))),py=h/float(max(1.0,float(logical[1])))
      mut e=win.check_event(window)
      while !is_nil(e) && !(is_int(e) && int(e)==0) {
         def int typ=win.event_type(e)
         def dict d=win.event_data(e)
         if !route_event(s,input,typ,d,w,h,px,py) { _=gui.feed_event(typ,d) }
         e=win.check_event(window)
      }
      if input["close"] { break }
      gui.prepare_input(window,w,h)
      def int now=ticks()
      def f64 elapsed=clamp(float(now-previous)/1000000000.0,0.0,0.1)
      previous=now
      def dict world=s["world"]
      def dict b=world["bridge"]
      if b["broken"] && !world["paused"] {
         accumulator=float(min(0.1,accumulator+elapsed))
         while accumulator>=1.0/60.0 { assert(step_world(world),"solver tick") accumulator-=1.0/60.0 }
      } else { accumulator=0.0 }
      def dict result=frame(s,w,h,snapshot!="" && shown+1==limit ? snapshot : "",int(fonts.get(0,0)))
      pending=to_str(result["action"])
      shown+=1
      runtime.close_on_timeout(window,start,timeout)
   }
   gui.set_fonts(0,0,0)
   _=runtime.retire_fonts(fonts,[])
}

fn run() int {
   def list args=cli.args()
   if args.contains("--help") || args.contains("-h") {
      print("voxel [--seed=NUMBER] [--gl|--vk]")
      print("River crossing: one procedural landscape, forest and destructible bridge.")
      print("Drag: orbit | Scroll: zoom | F: fit | Space: break/restore")
      print("N: new world | P: pause | .: step | R: restore | O: projection | Esc: quit")
      return 0
   }
   mut int seed=SEED
   mut int backend=int(gfx.BACKEND_VK)
   def str requested=common.env_lower("NY_UI_RENDER_BACKEND")
   if requested=="gl" || requested=="opengl" || common.env_truthy("NY_VOXEL_GL") { backend=int(gfx.BACKEND_GL) }
   for i in range(1,args.len) {
      def str opt=to_str(args[i])
      if opt=="--" { continue }
      if opt=="--gl" || opt=="-gl" || opt=="--opengl" { backend=int(gfx.BACKEND_GL) }
      elif opt=="--vk" || opt=="-vk" || opt=="--vulkan" { backend=int(gfx.BACKEND_VK) }
      elif str.startswith(opt,"--seed=") { seed=_seed(str.str_slice(opt,7,opt.len)) if seed<0 { eprint("Invalid seed") return 2 } }
      else { eprint("Unknown voxel option: "+opt) return 2 }
   }
   def list extent=app.app_window_extent_from_env(false,1120,760)
   def int width=int(extent[0]),height=int(extent[1])
   assert(gfx.set_backend_type(backend),"native renderer")
   def dict config=app.app_startup_render_config(4,true,true)
   def window=gfx.init_window(width,height,"Nytrix Voxel",0,bool(config["vsync"]),bool(config["filter_linear"]),int(config["msaa"]))
   assert(window && gfx.get_active_backend()==backend,"voxel window")
   def dict s=create(seed,true)
   assert(s.len>0,"create river crossing")
   _interactive(s,window,width,height)
   _=release(s)
   gfx.shutdown()
   0
}

#main { os.exit(run()) }
