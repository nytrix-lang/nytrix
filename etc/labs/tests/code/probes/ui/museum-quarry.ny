use core
use core.os.render.viewer.play.museum.voxel as voxel
use core.os.render.viewer.play.museum.session as session
use core.os.render.viewer.engine.assets.museum as route
use core.os.render.viewer.play.museum.game as museum
use core.os.render.viewer.engine.game as game
use core.math.parse.3d.gltf as gltf
use core.math.parse.3d.gltf.source as source
use core.math.physics.world as world

museum.register()
assert(game.info(route.lab)["peer"]=="","Lab starts without Terrain or Voxel")
for scene in [route.park,route.quarry] {
   assert(game.info(scene)["lazy"] && game.info(scene)["peer"]==route.lab,"both gates load on travel and lead home")
}

assert(voxel.stats()==[0,0,0],"no chunks before entry")
def raw="01234567890123456789"
def lab=source.register_memory("active",raw)
def park=source.register_memory("resident",raw)
assert(lab!="" && park!="" && source.register_memory("overflow",raw)=="","ordinary slots full")
def data=session.load(route.quarry)
def temp=source.register_memory("reused",raw,true)
assert(temp!="" && source.register_memory("extra",raw,true)=="","only one temporary gate slot")
assert(source.forget_memory(temp) && source.forget_memory(lab) && source.forget_memory(park),"all owners release")
data["scene_index"]=route.embedded_scene
def parts=gltf.gltf_to_mesh_group_indexed(data,0,0).get("parts",[])
assert(parts.len>0,"generated quarry")
def state=world.build(data,parts,true,{})
assert(state.contains("world"),"collision build")
def ptr tree=state["tree"]
voxel.step(tree,0.0,7.0)
assert(voxel.stats()[0]>=9 && voxel.stats()[2]>1000,"ground under the player is built before the first frame")
assert(voxel.stats()[1]>=500,"nested windows")
game.release_destination(route.quarry)
assert(voxel.stats()==[0,0,0],"release on return")
world.release(state)
voxel.release()
print("QUARRY-OK")
