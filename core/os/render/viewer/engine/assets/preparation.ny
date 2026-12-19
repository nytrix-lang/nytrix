;; One worker prepares one request. The renderer either takes the parsed
;; document after joining, or discards it and its pending memory source.
module core.os.render.viewer.engine.assets.preparation(prepare,discard)
use core
use core.os (ticks)
use core.math.parse.3d.gltf as gltf
use core.math.parse.3d.gltf.source as source
use core.os.render.viewer.engine.assets.museum as route
use core.os.render.viewer.museum.session as museum

fn prepare(str spec,str path) dict {
   def start=ticks()
   mut file=path
   if route.is_scene(spec) {
      def generated=museum.prepare(spec)
      if generated.contains("error") { return generated }
      file=to_str(generated.get("path",""))
   }
   if file=="" { return {"error":"Missing asset path"} }
   def parse=ticks()
   def data=gltf.load_gltf_file(file)
   if !is_dict(data) || data.contains("error") {
      def message=is_dict(data) ? to_str(data.get("error")) : "Could not parse glTF"
      return {"error":message,"path":file,"data":data}
   }
   {"path":file,"data":data,"generate_ns":parse-start,"parse_ns":ticks()-parse}
}

fn discard(dict result) {
   def data=result.get("data")
   if is_dict(data) { _=gltf.gltf_free_data(data) }
   _=source.forget_memory(to_str(result.get("path","")))
   result["data"]=nil
   result["path"]=""
}
