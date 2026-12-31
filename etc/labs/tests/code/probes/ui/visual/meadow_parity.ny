;; OpenGL vs Vulkan pixel parity for the island (meadow.glsl). Software drivers
;; only (run inside tmp/agents/env.sh: lavapipe + llvmpipe). One backend per
;; process; a third call compares the two raw dumps.
;;
;;   MEADOW_PARITY=vk MEADOW_PARITY_DIR=out ny meadow_parity.ny   -> out/vk-<view>.rgba + .png
;;   MEADOW_PARITY=gl MEADOW_PARITY_DIR=out ny meadow_parity.ny   -> out/gl-<view>.rgba + .png
;;   MEADOW_PARITY=compare MEADOW_PARITY_DIR=out ny meadow_parity.ny
;;
;; Fixed views, ocean clock at zero, no daylight clock (NY_DAY=0) and the same
;; scene block on both backends. Every pass takes the direct path (no compute
;; culling) so the two backends draw the same vertex numbers.
use core
use core.str as text
use core.math (sin,cos,abs)
use core.os (env,file_read,file_write)
use core.os.render as gfx
use core.os.render.viewer.graphics.geometry.matrix as mat
use core.os.render.viewer.engine.world.ground.meadow as meadow
use core.os.render.viewer.engine.world.ground.island as island
use core.os.render.viewer.graphics.environment.ocean as ocean
use core.os.render.viewer.graphics.lighting as lighting
use core.os.render.backend.vk.renderer as vk_pass

def int W=320
def int H=200

;; name, x, z, height above ground (absolute when the ground is ignored), yaw, pitch
def list VIEWS=[
   ["meadow",-30.0,20.0,1.7,45.0,-8.0,false],
   ["shore",-20.0,-70.0,1.8,0.0,-6.0,false],
   ["forest",-100.0,40.0,2.0,270.0,-4.0,false],
   ["horizon",0.0,0.0,8.0,180.0,1.0,false],
   ["above",-40.0,20.0,150.0,0.0,-70.0,true],
   ["under",-30.0,20.0,-1.5,45.0,10.0,false]
]

fn _str_env(str key,str fallback) str {
   def v=env(key)
   is_str(v) && v.len>0 ? to_str(v) : fallback
}

fn _view(list v) list {
   def f64 x=float(v[1]),z=float(v[2])
   def f64 y=bool(v[6]) ? float(v[3]) : island.ground(x,z)+float(v[3])
   def f64 yaw=float(v[4])*0.017453292519943295,pitch=float(v[5])*0.017453292519943295
   ;; yaw 0 faces -Z, 90 faces +X.
   def f64 fx=sin(yaw)*cos(pitch),fy=sin(pitch),fz= -cos(yaw)*cos(pitch)
   def proj=mat.mat4_perspective(60.0*0.017453292519943295,float(W)/float(H),0.1,9000.0)
   def view=mat.mat4_look_at_xyz(x,y,z,x+fx,y+fy,z+fz,0.0,1.0,0.0)
   [mat.mat4_mul_into(proj,view,mat.mat4_identity()),x,y,z,fx,fy,fz]
}

mut any _fb=0

;; MEADOW_PARITY_CULL=1: the default game path (compute blade/tree cull,
;; voxel trees and probe GI) instead of the direct passes.
def bool _cull=_str_env("MEADOW_PARITY_CULL","0")=="1"

fn _frame(list c,bool keep) bool {
   assert(gfx.begin_frame_clear(0xff806040),"begin frame")
   gfx.set_view_proj(c[0])
   ocean.reset()
   if gfx.get_active_backend()==int(gfx.BACKEND_VK) {
      ;; The scene block the GL backend stages itself (gl/meadow.ny _stage_scene).
      _=vk_pass.configure_lighting(c[0],false,false,0.0,0.0,lighting.exposure,lighting.tone,lighting.display,
         -0.40,0.82,0.42,-1.0,lighting.red,lighting.green,lighting.blue,lighting.overcast,false,
         0.0,false,lighting.radius,lighting.sun_diameter,lighting.ao_mode,0,0,false,1.0)
   }
   def bool ok=meadow.draw(c[0],float(c[1]),float(c[2]),float(c[3]),float(c[4]),float(c[5]),float(c[6]),1.0,0.0,0.0,0.0,0,!_cull)
   ;; GL reads its open back buffer; Vulkan copies the presented image.
   def bool gl=gfx.get_active_backend()==int(gfx.BACKEND_GL)
   if keep && gl { _fb=gfx.read_framebuffer() }
   if keep && !gl { gfx.request_frame_capture() }
   assert(gfx.end_frame(),"end frame")
   if keep && !gl { _fb=gfx.read_framebuffer() }
   ok
}

fn _render(str which,str dir) {
   assert(gfx.set_backend_type(which=="gl" ? gfx.BACKEND_GL : gfx.BACKEND_VK) &&
      gfx.init_window(W,H,"Meadow parity",0,false,false,1),"native window")
   assert(gfx.meadow_supported(),"meadow supported on "+which)
   _=meadow.prepare()
   for v in VIEWS {
      def list c=_view(v)
      ;; Software drivers compile each pass group on first use; the probe GI
      ;; traces a quarter of its probes per frame.
      for _ in range(_cull ? 6 : 1) { assert(_frame(c,false),"meadow draw "+to_str(v[0])) }
      assert(_frame(c,true),"meadow draw "+to_str(v[0]))
      def fb=_fb
      assert(is_dict(fb) && int(fb.get("width",0))==W && int(fb.get("height",0))==H,"readback")
      def ptr px=fb.get("data",0)
      def raw=bytes(W*H*4)
      memcpy(raw,px,W*H*4)
      _=file_write(dir+"/"+which+"-"+to_str(v[0])+".rgba",raw)
      mut int r=0,g=0,b=0
      for i in range(W*H) { r+=load8(px,i*4) g+=load8(px,i*4+1) b+=load8(px,i*4+2) }
      print("MEADOW",which,v[0],"mean",r/(W*H),g/(W*H),b/(W*H))
   }
   _=gfx.close_window()
}

fn _compare(str dir) {
   mut int worst=0
   for v in VIEWS {
      def str name=to_str(v[0])
      def a=file_read(dir+"/vk-"+name+".rgba")
      def b=file_read(dir+"/gl-"+name+".rgba")
      match a {
         ok(va) -> { match b {
               ok(vb) -> {
                  assert(va.len==W*H*4 && vb.len==W*H*4,"dump sizes")
                  mut int sum=0,off=0
                  for i in range(W*H) {
                     mut int d=0
                     for k in range(3) { def int e=abs(load8(va,i*4+k)-load8(vb,i*4+k)) if e>d { d=e } sum+=e }
                     if d>24 { off+=1 }
                  }
                  ;; Mean absolute error per channel x100, and per-mille of pixels off by more than 24.
                  def int mae=sum*100/(W*H*3)
                  def int bad=off*1000/(W*H)
                  print("PARITY",name,"mae_x100",mae,"off_permille",bad)
                  if bad>worst { worst=bad }
               }
               err(_) -> { print("PARITY",name,"missing gl dump") worst=1000 }
            } }
         err(_) -> { print("PARITY",name,"missing vk dump") worst=1000 }
      }
   }
   def int limit=int(text.atoi(_str_env("MEADOW_PARITY_LIMIT","1000")))
   assert(worst<=limit,"meadow parity within "+to_str(limit)+" per mille")
   print("MEADOW-PARITY-OK worst_permille",worst)
}

def str mode=_str_env("MEADOW_PARITY","compare")
def str dir=_str_env("MEADOW_PARITY_DIR","build/meadow-parity")

if mode=="compare" { _compare(dir) } else { _render(mode,dir) }
