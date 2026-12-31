;; Four compute and indirect meadow frames. Run under the CPU Vulkan
;; driver with validation, headless rendering and no display.
use core
use core.common as common
use core.os.render as gfx
use core.os.render.backend.vk as vk
use core.os.render.backend.vk.compute.blades as blades
use core.os.render.viewer.graphics.geometry.matrix as mat

if common.env_trim("VK_DRIVER_FILES")!="/usr/share/vulkan/icd.d/lvp_icd.json" { exit(0) }
assert(gfx.set_backend_type(gfx.BACKEND_VK) && gfx.init_window(64,64,"Grass",0,false,false,1),"init")
def near=[4,4,0.0,1.8,0.0,0.0,0.6,1.0,11.0,8.0,0.0,0.0,-1.0,0.0,0.0,0.0,0.0,1.0]
def mid=clone(near)
mid[7]=2.0 mid[8]=32.0
for i in range(4) {
   assert(gfx.begin_frame_clear(gfx.BLACK),"begin")
   gfx.set_view_proj(mat.mat4_identity(),true)
   assert(gfx.meadow_blades([],mid)==0,"missing matrix")
   assert(gfx.meadow_blades(mid,near)==0,"reversed bands")
   def int addr=gfx.meadow_blades(near,mid)
   assert(addr!=0 && addr==blades.address(),"ready")
   assert(!gfx.draw_meadow_records(2,addr),"band")
   assert(!gfx.draw_meadow_culled(4,addr),"kind")
   assert(!gfx.draw_meadow_records(0,addr+16),"stale address")
   def grass=clone(near)
   grass[7]=11.0
   gfx.set_model_matrix(grass)
   assert(gfx.draw_meadow_records(0,addr),"near indirect")
   grass[7]=12.0 grass[8]=32.0
   gfx.set_model_matrix(grass)
   assert(gfx.draw_meadow_records(1,addr),"mid indirect")
   assert(gfx.end_frame(),"submit")
}

vk.wait_idle()
gfx.shutdown()
assert(blades.address()==0,"release")
print("MEADOW-DRAW-OK")
