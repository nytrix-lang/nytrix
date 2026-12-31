;; Real Vulkan G-buffer and pool oracle.
;; NYTRIX_VK_ALLOW_HEADLESS=1 NY_UI_BACKEND=none NY_UI_HEADLESS=1
;; NY_UI_GIBS_CAPACITY=7 NY_UI_GIBS=1 build/release/ny-full --run=native
;;   etc/labs/tests/code/probes/ui/visual/vulkan_gibs.ny
use core
use core.os.render as gfx
use core.os.render.viewer.graphics.geometry.matrix as mat
use core.os.render.backend.vk.renderer as vr
use core.os.render.backend.vk.lighting.gibs as gibs
use core.os.render.viewer.graphics.effects.postfx as postfx

def int W=65, H=49
def list ID=mat.mat4_identity()
def list VP=mat.mat4_ortho(-1.0,1.0,-1.0,1.0,0.1,10.0)
def int WHITE=0xffffffff
assert(gfx.set_backend_type(gfx.BACKEND_VK),"select Vulkan")
assert(gfx.init_window(W,H,"GIBS pool",0,false,false,1),"native GPU")
assert(gfx.get_active_backend()==int(gfx.BACKEND_VK),"Vulkan backend")
def ptr vertices=zalloc(6*64)
def list corners=[[-2.0,-2.0],[2.0,-2.0],[2.0,2.0],[-2.0,-2.0],[2.0,2.0],[-2.0,2.0]]
for i in range(6) {
   def p=corners[i]
   gfx.push_vertex(vertices+i*64,float(p[0]),float(p[1]),-2.0,0.0,0.0,WHITE,0,0.0,0.0,1.0)
}

def mesh=gfx.mesh_create_cpu(vertices,6,false,{"unlit":false,"no_cull":true,"vc_mode":1})
assert(is_dict(mesh),"real mesh")
def owner={"parts":[{"mesh":mesh,"visible":true}],"parts_count":1}

fn capture(list model,bool draw,bool engine_path=false,any source=mesh) dict {
   assert(gfx.begin_frame_clear(0xff000000),"begin")
   gfx.set_view_proj(VP,true)
   gfx.set_model_matrix(model)
   gfx.set_cam_pos(0.0,0.0,0.0)
   if engine_path {
      assert(postfx.prepare_scene(owner,model,VP,0xff000000,mesh),"Engine geometry preparation")
   } else {
      assert(vr.begin_geometry_pass(4),"surfel capture")
      if draw {
         assert(gfx.draw_mesh(source),"geometry draw")
      }
      assert(vr.finish_geometry_pass(),"capture and compute")
   }
   assert(gfx.end_frame(),"submit frame")
   def stats=gibs.snapshot(true)
   assert(is_dict(stats) && stats.len>0,"GPU-completed stats")
   def int cap=int(stats["capacity"])
   assert(cap==7,"test uses seven-slot pool")
   assert(int(stats["free"])+int(stats["active"])==cap && int(stats["errors"])==0,"bounded pool partition")
   mut list seen=[]
   for entry in stats["entries"] {
      def int slot=int(entry["slot"])
      assert(slot>=0 && slot<cap && !seen.contains(slot),"unique active slot")
      seen=seen.append(slot)
      def list n=entry["normal"]
      assert(float(n[2])>0.95,"captured geometric normal")
      assert(abs(float(entry["world"][2])+2.0)<0.002,"reconstructed geometry depth")
      assert(abs(float(entry["radius"])-16.0/float(H))<0.003,"constant eight-pixel radius")
   }
   for free_slot in stats["available"] {
      def int slot=int(free_slot)
      assert(slot>=0 && slot<cap && !seen.contains(slot),"unique free slot")
      seen=seen.append(slot)
   }
   assert(seen.len==cap,"every slot accounted for exactly once")
   mut list indexed=[]
   for slot in stats["indexed"] {
      assert(!indexed.contains(slot),"unique index entries")
      indexed=indexed.append(slot)
   }
   assert(indexed.len==int(stats["active"]) && int(stats["inner"])+int(stats["outer"])==indexed.len,"hybrid index covers every active surfel")
   for entry in stats["entries"] { assert(indexed.contains(entry["slot"]),"active slot is indexed") }
   print(["gibs",stats["frame"],stats["active"],stats["spawned"],stats["recycled"],stats["retained"],stats["dropped"],stats["moved"]])
   stats
}

def a=capture(ID,true)
assert(int(a["tiles"])==20 && int(a["active"])==7 && int(a["spawned"])==7 && int(a["dropped"])==13,"odd tiles and bounded exhaustion")
assert(int(a["outer"])==7 && int(a["inner"])==0,"far geometry in outer trapezoids")
def b=capture(ID,true)
assert(int(b["retained"])==7 && int(b["spawned"])==0 && int(b["recycled"])==0,"static frame retains surfels")
def translated=mat.mat4_translate(0.02,0.0,0.0)
def c=capture(translated,true)
assert(int(c["moved"])==7 && int(c["retained"])==7,"rigid transform updates persistent local anchors")
def d=capture(translated,false)
assert(int(d["active"])==0 && int(d["recycled"])==7 && int(d["free"])==7,"empty geometry recycles all slots")
def e=capture(ID,true,true)
assert(int(e["active"])==7 && int(e["spawned"])==7,"Engine prepare_scene spawns from real geometry")

fn make_skin(bool mixed) dict {
   def ptr v=zalloc(6*64), ix=zalloc(6*2), ids=zalloc(6*16), weights=zalloc(6*16)
   for i in range(6) {
      def p=corners[i]
      gfx.push_vertex(v+i*64,float(p[0]),float(p[1]),-2.0,0.0,0.0,WHITE,0,0.0,0.0,1.0)
      store16(ix,i,i*2)
      store32(ids,1,i*16)
      store32_f32(weights,mixed ? 0.5 : 1.0,i*16)
      if mixed { store32_f32(weights,0.5,i*16+4) }
   }
   def m=gfx.mesh_create_skinned(v,6,ix,6,ids,weights,2,{"unlit":false,"no_cull":true,"mesh_tasks":false,"vc_mode":1})
   free(ids,weights)
   assert(is_dict(m),"skinned mesh")
   m
}

def ptr bones=zalloc(128)

fn pose(f64 shift) {
   for j in range(2) {
      def int o=j*64
      store32_f32(bones,1.0,o) store32_f32(bones,1.0,o+20)
      store32_f32(bones,1.0,o+40) store32_f32(bones,1.0,o+60)
   }
   store32_f32(bones,shift,64+48)
}

def single=make_skin(false)
pose(0.0)
assert(gfx.mesh_set_skin_pose(single,bones,2),"bind pose")
def f=capture(ID,true,false,single)
assert(int(f["skinned"])==7 && int(f["spawned"])==7,"certified single bone")
pose(0.02)
assert(gfx.mesh_set_skin_pose(single,bones,2),"joint moves, model unchanged")
def g=capture(ID,true,false,single)
assert(int(g["retained"])==7 && int(g["moved"])==7 && int(g["skinned"])==7,"bone-local anchors follow pose")
def mixed=make_skin(true)
assert(gfx.mesh_set_skin_pose(mixed,bones,2),"mixed pose")
def h=capture(ID,true,false,mixed)
assert(int(h["skinned"])==0 && int(h["recycled"])==7,"mixed bone geometry cannot reuse rigid anchor")
def i=capture(ID,true,false,mixed)
assert(int(i["retained"])==0 && int(i["recycled"])==7 && int(i["spawned"])==7,"mixed skin conservatively respawns")
assert(gfx.mesh_destroy(single) && gfx.mesh_destroy(mixed),"skin cleanup")
free(bones)
assert(gfx.mesh_group_destroy(owner),"mesh cleanup")
gfx.shutdown()
print("GIBS-GPU-POOL-OK")
