;; Generate only the scene the Engine actually requests. Source lifetime is
;; transferred to the renderer on successful load; no GLB cache is written.
module core.os.render.viewer.museum.session(generate,prepare,load)
use core.math.parse.3d.gltf.load as gltf
use core
use core.math.parse.3d.gltf.builder as gb
use core.math.parse.3d.gltf.compose as compose
use core.math.parse.3d.gltf.source as source
use core.os.render.viewer.museum.author as author
use core.os.render.viewer.museum.rig as rig
use core.os.render.viewer.museum.probes as probes
use core.os.render.viewer.museum.stress as stress
use core.os.render.viewer.engine.assets.museum as route

fn generate(str spec) dict {
   if !route.is_scene(spec) { return {"error":"Unknown generated Museum scene"} }
   mut bytes blob=bytes(0)
   if spec==route.park || spec==route.chamber {
      def dict model=author.create("",{"chamber":spec==route.chamber})
      if !bool(model.get("ok",false)) { return {"error":model.get("error","Museum generation failed")} }
      blob=compose.encode_model(model)
   } elif spec==route.mannequin || spec==route.servo {
      def dict ctx=rig.create(spec==route.servo ? "servo" : "motion")
      if ctx.len==0 { return {"error":"Rig generation failed"} }
      blob=gb.encode(ctx)
   } else {
      def info=route.preview(spec)
      def idx=int(info["index"])
      def ctx=info["kind"]=="probe" ? probes.make_case(idx) : stress.make_case(idx)
      if ctx.len==0 { return {"error":"Could not generate "+spec} }
      blob=gb.encode(ctx)
   }
   if blob.len==0 { return {"error":"Generated GLB encoding failed"} }
   {"name":route.title(spec),"blob":blob}
}

fn prepare(str spec) dict {
   def model=generate(spec)
   if model.contains("error") { return model }
   def str name=model["name"]
   def bytes blob=model["blob"]
   def str file=source.register_memory(name,blob)
   if file=="" { return {"error":"Could not register generated scene"} }
   {"path":file,"name":name}
}

fn load(str spec) dict {
   "Parse a generated scene for offline inspection or simulation."
   def request=prepare(spec)
   if request.contains("error") { return request }
   def str file=request["path"]
   def data=gltf.load_gltf_file(file)
   _=source.forget_memory(file)
   data
}
