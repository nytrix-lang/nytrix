;; Generate only the scene the Engine actually requests. Source lifetime is
;; transferred to the renderer on successful load.
;;
;; The park, lab, quarry and pieces GLBs are cached on disk under cache_dir()/museum.
;; The key covers everything generation reads: the scene and its options,
;; the model folder, CACHE_EDITION, and the size and mtime of exactly the
;; source files the generator imports, found by walking `use` lines from
;; this module (viewer, glTF and physics modules). Editing play
;; code such as the HUD or weapons keeps the cache; editing anything the
;; generator reaches regenerates. Without sources on disk the executable
;; stands in. NY_MUSEUM_CACHE=0 turns it off.
module core.os.render.viewer.play.museum.session(generate,prepare,load,cache_key)
use core.math.parse.3d.gltf.load as gltf
use core
use core.math.parse.3d.gltf.builder as gb
use core.math.parse.3d.gltf.compose as compose
use core.math.parse.3d.gltf.source as source
use core.os.render.viewer.play.museum.author as author
use core.os.render.viewer.play.museum.voxel as voxel
use core.os.render.viewer.play.player.rig as rig
use core.os.render.viewer.play.player.rig.player as player
use core.os.render.viewer.base.diagnostics.gltf.probes as probes
use core.os.render.viewer.base.diagnostics.gltf.stress as stress
use core.os.render.viewer.engine.assets.museum as route
use core.os (file_read,file_write,file_exists,file_rename,file_remove,pid,ticks)
use core.os.path as path
use core.os.fs as fs
use core.common as cmn
use core.str (str_slice)
use core.os.render.viewer.play.museum.scene_key as scene_key

fn cache_key(str spec,bool live_ground) str {
   scene_key.key(author.model_root(),spec,live_ground && spec==route.park,player.EDITION,player.kelp())
}

fn _cache_slug(str spec) str { spec==route.quarry ? "quarry" : spec==route.lab ? "lab" : (spec==route.pieces ? "pieces" : "park") }

fn _cached(str spec,bool live_ground) dict {
   "Cached blob for this exact input set, or {key} to store under after generating."
   if !(spec==route.quarry || spec==route.park || spec==route.pieces || spec==route.lab) || cmn.env_falsey("NY_MUSEUM_CACHE") { return {} }
   def str key=cache_key(spec,live_ground)
   if key.len<16 { return {} }
   def str dir=path.join(path.cache_dir(),"museum")
   def str file=path.join(dir,_cache_slug(spec)+"-"+str_slice(key,0,16)+".glb")
   if file_exists(file) {
      match file_read(file) {
         ok(blob) -> { if blob.len>20 && load32(blob,0)==0x46546c67 && load32(blob,4)==2 && load32(blob,8)==blob.len { return {"key":key,"file":file,"blob":blob} } }
         err(e) -> { _=e }
      }
   }
   {"key":key,"file":file,"dir":dir}
}

fn _remember(dict slot,any blob) {
   "Write the blob atomically and drop older entries for the same scene."
   if !slot.contains("dir") { return }
   def str dir=slot["dir"],file=slot["file"]
   if !fs.is_dir(dir) { _=fs.make_dir(dir) }
   def str part=file+"."+to_str(pid())+"."+to_str(ticks())+".part"
   match file_write(part,blob) {
      ok(n) -> { if int(n)!=blob.len { _=file_remove(part) return } }
      err(e) -> { _=e return }
   }
   match file_rename(part,file) { ok(z) -> { _=z } err(e) -> { _=e _=file_remove(part) return } }
   def str prefix=path.basename(file)
   ;; The name is "<slug>-<16 hex>.glb": the suffix is 21 characters. (Cutting
   ;; 20 kept the dash, so no older entry ever matched and 2 GB piled up.)
   def str slug=str_slice(prefix,0,prefix.len-21)
   for name in fs.list_dir(dir) {
      def str n=to_str(name)
      if n!=prefix && n.len==prefix.len && str_slice(n,n.len-4,n.len)==".glb" && str_slice(n,0,slug.len+1)==slug+"-" { _=file_remove(path.join(dir,n)) }
   }
}

fn generate(str spec,bool live_ground=false) dict {
   if !route.is_scene(spec) { return {"error":"Unknown generated Museum scene"} }
   if comptime { os()=="web" } {
      if spec==route.lab {
         match file_read("assets/museum/lab.glb") {
            ok(raw) -> { if raw.len>20 { return {"name":route.title(spec),"blob":raw} } }
            err(e) -> { _=e }
         }
         return {"error":"Missing browser Lab scene. Rebuild the Museum web pack."}
      }
   }
   mut bytes blob=bytes(0)
   if spec==route.quarry || spec==route.park || spec==route.pieces || spec==route.lab {
      def dict slot=_cached(spec,live_ground)
      if slot.contains("blob") {
         if cmn.env_truthy("NY_SCENE_STAGE_TRACE") { print("[scene:stage] cache hit",slot["file"]) }
         return {"name":route.title(spec),"blob":slot["blob"]}
      }
      def options=spec==route.quarry ? {"recipe":voxel.recipe()} :
      {"lab":spec==route.lab || spec==route.pieces,"live_ground":live_ground && spec==route.park,"merge":spec!=route.pieces}
      def dict model=author.create("",options)
      if !bool(model.get("ok",false)) { return {"error":model.get("error","Museum generation failed")} }
      blob=compose.encode_model(model)
      if blob.len>0 {
         _remember(slot,blob)
         if cmn.env_truthy("NY_SCENE_STAGE_TRACE") { print("[scene:stage] cache store",slot.get("file","off")) }
      }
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

fn prepare(str spec,bool live_ground=false) dict {
   def model=generate(spec,live_ground)
   if model.contains("error") { return model }
   def str name=model["name"]
   ;; Bytes when generated, a binary string when read from the cache.
   def blob=model["blob"]
   def str file=source.register_memory(name,blob,spec==route.quarry)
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
