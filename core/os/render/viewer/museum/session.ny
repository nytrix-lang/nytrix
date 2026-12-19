;; Generate only the scene the Engine actually requests. Source lifetime is
;; transferred to the renderer on successful load; no GLB cache is written.
module core.os.render.viewer.museum.session(prepare)
use core
use core.math.parse.3d.gltf.builder as gb
use core.math.parse.3d.gltf.compose as compose
use core.math.parse.3d.gltf.source as source
use core.os.render.viewer.museum.author as author
use core.os.render.viewer.museum.rig as rig
use core.os.render.viewer.engine.assets.museum as route

fn prepare(str spec) dict {
   if !route.is_scene(spec) { return {"error":"Unknown generated Museum scene"} }
   mut bytes blob=bytes(0)
   if spec==route.park {
      def dict model=author.create()
      if !bool(model.get("ok",false)) { return {"error":model.get("error","Museum generation failed")} }
      blob=compose.encode_model(model)
   } else {
      def dict ctx=rig.create(spec==route.servo ? "servo" : "motion")
      if ctx.len==0 { return {"error":"Rig generation failed"} }
      blob=gb.encode(ctx)
   }
   if blob.len==0 { return {"error":"Generated GLB encoding failed"} }
   def str name=route.title(spec)
   def str file=source.register_memory(name,blob)
   if file=="" { return {"error":"Could not register generated scene"} }
   {"path":file,"name":name}
}
