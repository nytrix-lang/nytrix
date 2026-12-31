use core
use core.math.parse.3d.gltf as gltf
use core.os.render.viewer.engine.assets.museum as museum
use core.os.render.viewer.play.museum.session as session

def path = museum.lab
mut data = session.load(path)
data["scene_index"] = museum.embedded_scene
def group = gltf.gltf_to_mesh_group_indexed(data,0,0)
def parts = group.get("parts",[])
use core.math.physics.world as world
use core.math.physics.storage as st
use core.math.physics.solver as solver

def time=ticks()
def state=world.build(data,parts,true,{})
def ptr w=state.get("world")
def imported=ticks()
print("build ms",float(imported-time)*0.000001)

fn cycle(ptr w) {
   mut i,a,c=0,0,0
   def start=ticks()
   def int before=__runtime_alloc_count()
   while i<120 {
      assert(solver.step(w),"tick")
      a+=st.active_count(w) c+=st.contact_count(w)
      i+=1
   }
   def int delta=__runtime_alloc_count()-before
   assert(delta==0,"unexpected allocation in physics step")
   def ms=float(ticks()-start)*0.000001
   print("120 steps",ms,"ms",delta,"allocations",a,c,"active and contacts",solver.checksum(w))
}

cycle(w)
cycle(w)
cycle(w)
cycle(w)
world.release(state)
0
