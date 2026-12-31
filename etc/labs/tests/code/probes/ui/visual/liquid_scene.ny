;; Isolated survey site, no editor, meadow dispatch, sound or gameplay loop.
use core
use core.common as cm
use core.math (sqrt)
use core.math.physics.bvh (read_f)
use core.math.nav.shoal as sea
use core.os.render as gfx
use core.os.render.viewer.graphics.geometry.matrix as m
use core.os.render.viewer.graphics.environment.liquid as water
use core.os.render.viewer.graphics.environment.ocean as ocean
use core.os.render.viewer.graphics.effects.liquid as fx
use core.os.render.viewer.graphics.effects.style as look
use core.os.render.backend.gl.post as gl
use core.os.render.backend.vk.effects.style as vk
use core.os.render.viewer.play.museum.trench as reef
use core.os.render.viewer.engine.world.parts.solid as solid
use core.os.render.viewer.engine.world.ground.island as island

def bool ogl=cm.env_truthy("NY_LIQUID_GL")
def int W=960,H=600
def str folder=cm.env_trim("NY_LIQUID_OUT")
def ptr words=zalloc(256)
def list volumes=[water.sea()]
def list world=m.mat4_identity()
def list sun=[0.35,0.79,-0.50]

fn floor_sample(f64 x,f64 z) {
   def f64 y=island.ground(x,z)
   solid.vertex(x,y-0.18,z,y> -2.35 ? 0xff548750 : 0xff91baca)
}

fn surroundings() {
   ;; Low frequency island outside the 36 m dune patch. In play this
   ;; comes from the full landscape renderer. Keep this probe isolated.
   for row in range(4) {
      def int id= -94000-row
      if solid.replay(id,[]) { continue }
      solid.reserve(9600)
      def int first=solid.mark()
      for j in range(20) {
         def f64 z= -175.0+2.0*float(row*20+j)
         for i in range(80) {
            def f64 x= -160.0+2.0*float(i)
            if x> -94.0 && x< -68.0 && z> -109.0 && z< -83.0 { continue }
            floor_sample(x,z) floor_sample(x+2.0,z) floor_sample(x,z+2.0)
            floor_sample(x+2.0,z) floor_sample(x+2.0,z+2.0) floor_sample(x,z+2.0)
         }
      }
      solid.keep(id,[],first)
   }
   solid.flush()
}

fn view(f64 y,f64 pitch,int side,f64 storm,dict history) {
   def f64 height=y== -2.35 ? y+ocean.swell_height(-80.0,-84.2,12.0,1.0,ocean.storm()) : y
   def list eye=[-80.0,height,-84.2]
   def list target=[-80.0,height+pitch,-94.2]
   if history.get("shark",false) {
      def ptr school=reef.animals()
      def int a=sea.row(0)
      def f64 vx=read_f(school,a+3),vz=read_f(school,a+5),speed=sqrt(vx*vx+vz*vz)
      target[0]= -80.0+read_f(school,a)
      target[1]= -2.35+read_f(school,a+1)
      target[2]= -94.0+read_f(school,a+2)
      eye[0]=float(target[0])+(4.7*vz+1.15*vx)/speed
      eye[1]=float(target[1])-0.43
      eye[2]=float(target[2])-(4.7*vx-1.15*vz)/speed
   }
   def list view=m.mat4_look_at(eye,target,[0.0,1.0,0.0])
   def list vp=m.mat4_mul(m.mat4_perspective(1.13,side==0 ? 1.6 : 0.8,0.045,180.0),view)
   def list draw=clone(vp)
   if side!=0 {
      for k in range(4) { draw[2+k*4]=0.5*(float(vp[2+k*4])+float(side)*float(vp[5+k*4])) }
      gfx.subview_clip(side<0 ? 0 : W/2,0,W/2,H)
   }
   gfx.set_view_proj(draw,true)
   gfx.set_model_matrix(world)
   surroundings()
   reef.draw(world)
   gfx.subview_clip(0,0,-1,-1)
   assert(look.active(),"survey registered for scene resolve")
   look.fill(words,vp,eye,0.045,180.0,1.0,sun,12.0,W,H)
   if history.get("world",false) {
      assert(fx.pending.len==39,"world submits liquid before the look")
      assert(ogl ? gl.style(words) : vk.apply(words),"real world and look composite")
      return
   }
   def list rect=[side>0 ? 0.5 : 0.0,0.0,side==0 ? 1.0 : 0.5,1.0]
   def list params=fx.frame(history,volumes,eye,-2.35,12.0,storm,rect,1.0,float(history.get("flash",0.0)),float(history.get("portal",0.0)),true,0.36,vp)
   assert(ogl ? gl.liquid(words,params) : vk.liquid(words,params),"liquid depth composite")
}

fn shot(str name,f64 y,f64 pitch,f64 storm=0.15,int debug=0) {
   water.configure(2,2,debug,1.0,1.0,name=="no-caustics" ? 0.0 : 1.0,1.0,1.0,1.0)
   assert(gfx.begin_frame_clear(gfx.BLACK),"begin")
   if name=="split" {
      view(-1.5,-2.0,-1,storm,{})
      view(-7.8,0.12,1,storm,{})
   } elif name=="shark" { view(y,pitch,0,storm,{"shark":true}) }
   elif name=="world" { view(y,pitch,0,storm,{"world":true}) }
   elif name=="lightning" { view(y,pitch,0,storm,{"flash":1.0}) }
   elif name=="portal" { view(y,pitch,0,storm,{"portal":0.8}) }
   elif name=="crossing" {
      def history={}
      _=water.camera(history,volumes,[-80.0,-3.0,-84.2],11.95)
      view(y,pitch,0,storm,history)
   } else { view(y,pitch,0,storm,{}) }
   gfx.request_frame_capture()
   assert(gfx.end_frame(),"end")
   def str path=folder+"/"+(ogl ? "gl-" : "vk-")+name+".png"
   assert(gfx.snapshot(path),"readback")
   print(path)
}

assert(folder.len>0 && cm.env_trim("GALLIUM_DRIVER")=="llvmpipe" && cm.env_trim("VK_DRIVER_FILES")=="/usr/share/vulkan/icd.d/lvp_icd.json","private software driver")
gfx.set_backend_type(ogl ? gfx.BACKEND_GL : gfx.BACKEND_VK)
assert(gfx.init_window(W,H,"Drowned Garden",0,false,false,1),"window")
assert(gfx.get_active_backend()==int(ogl ? gfx.BACKEND_GL : gfx.BACKEND_VK),"real requested backend")
look.open_world(0.0)
def state={},body={"x":-80.0,"y":-8.3,"z":-84.2}
for i in range(23) { reef.update(state,body,0.1) }
shot("world",-7.8,0.25)
shot("day",-7.8,0.12)
shot("shark",-7.0,0.0)
shot("line",-2.35,0.0)
shot("ceiling",-7.0,18.0)
shot("split",0.0,0.0)
shot("storm",-7.8,0.12,0.97)
shot("lightning",-7.8,0.12,0.97)
shot("portal",-7.8,0.12,0.97)
shot("no-caustics",-7.8,0.12)
shot("crossing",-2.23,-1.75)
shot("mask",-2.35,0.0,0.15,1)
shot("light",-7.8,0.12,0.15,2)
shot("flow",-7.8,0.12,0.15,3)
shot("depth",-7.8,0.12,0.15,4)
reef.release()
solid.release()

if ogl { gl.release() } else { vk.release() }
gfx.shutdown()
free(words)
print("DROWNED-GARDEN-OK")
