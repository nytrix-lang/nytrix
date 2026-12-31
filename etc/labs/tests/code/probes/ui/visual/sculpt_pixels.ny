;; Render the same patch before, during and after a hand edit. Run by hand
;; on a native window: MEADOW_PARITY=gl selects OpenGL, otherwise Vulkan.
use core
use core.common as common
use core.os.render.viewer.engine.world.ground.sculpt as sculpt
use core.os.render.viewer.engine.world.ground.island as island
use core.math.physics.bvh as tri
use core.os.render as gfx
use core.os.render.viewer.graphics.geometry.relief as relief
use core.os.render.viewer.graphics.geometry.matrix as mat
use core.os.render.viewer.graphics.lighting as lighting
use core.os.render.backend.vk.renderer as vk_pass

def bool gl=common.env_trim("MEADOW_PARITY")=="gl"
assert(gfx.set_backend_type(gl ? gfx.BACKEND_GL : gfx.BACKEND_VK) && gfx.init_window(224,144,"Sculpt",0,false,false,1),"native window")
assert(gfx.meadow_supported(),"meadow support")
def view=mat.mat4_look_at_xyz(-2.0,3.8,5.0,-2.0,0.0,-1.0,0.0,1.0,0.0)
def vp=mat.mat4_mul(mat.mat4_perspective(1.04719755,224.0/144.0,0.1,9000.0),view)
def field=[4,4,-2.0,3.8,5.0,12.0,0.6,13.0,6144.0,96.0,0.0,-0.535,-0.845,0.2,0.0,0.0,0.0,1.0]

fn shot(list vp,list field,bool gl) ptr {
   assert(gfx.begin_frame_clear(0xff262415),"begin")
   gfx.set_view_proj(vp,true)
   if !gl {
      _=vk_pass.configure_lighting(vp,false,false,0.0,0.0,lighting.exposure,lighting.tone,lighting.display,
         -0.40,0.82,0.42,-1.0,lighting.red,lighting.green,lighting.blue,lighting.overcast,false,
         0.0,false,lighting.radius,lighting.sun_diameter,lighting.ao_mode,0,0,false,1.0)
   }
   gfx.set_model_matrix(field)
   assert(gfx.draw_meadow(96*96*6),"ground")
   mut any fb=0
   if gl { fb=gfx.read_framebuffer() } else { gfx.request_frame_capture() }
   assert(gfx.end_frame(),"submit")
   if !gl { fb=gfx.read_framebuffer() }
   assert(is_dict(fb) && int(fb["width"])==224 && int(fb["height"])==144,"readback")
   ;; Copy inside this function: returning the dict's boxed address through
   ;; a ptr result left it tagged on Vulkan, and the comparison crashed.
   def ptr keep=malloc(224*144*4)
   memcpy(keep,fb["data"],224*144*4)
   free(fb["data"])
   keep
}

free(shot(vp,field,gl))
def ptr original=shot(vp,field,gl)
assert(relief.available,"editable terrain")
def ptr root=tri.create(512)
for j in range(-8,8) { for i in range(-8,8) {
      def f64 x=float(i*2),z=float(j*2-1)
      def f64 a=island.ground(x,z),b=island.ground(x+2.0,z),c=island.ground(x,z+2.0),d=island.ground(x+2.0,z+2.0)
      _=tri.add(root,x,a,z,x,c,z+2.0,x+2.0,b,z)
      _=tri.add(root,x+2.0,b,z,x,c,z+2.0,x+2.0,d,z+2.0)
   } }
assert(tri.build(root),"meadow collision")
def target=sculpt.aim(root,[-2.0,3.0,-1.0],[0.0,-1.0,0.0],4.0)
target["mode"]="Cliff" target["mirror"]=1
def journal={"record":true}
for i in range(3) { assert(sculpt.apply(root,target,0.85,journal),"raise") }
def ptr raised=shot(vp,field,gl)
for i in range(3) { assert(sculpt.history(root,journal,false),"restore") }
tri.destroy(root)
def ptr restored=shot(vp,field,gl)
mut int changed=0,errors=0
for i in range(224*144) {
   if load32(original,i*4)!=load32(raised,i*4) { changed+=1 }
   if load32(original,i*4)!=load32(restored,i*4) { errors+=1 }
}

print("changed",changed,"residual",errors)
assert(changed>500 && errors==0,"visible and reversible")
free(original) free(raised) free(restored)
relief.reset()
assert(gfx.shutdown(),"shutdown")
print("SCULPT-PIXELS-OK")
