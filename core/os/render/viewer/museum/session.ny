;; Generate only the scene the Engine actually requests. Source lifetime is
;; transferred to the renderer on successful load.
;;
;; The park and chamber GLBs are cached on disk under cache_dir()/museum.
;; The key covers everything generation reads: the scene and its options,
;; the model folder, CACHE_EDITION, and the size and mtime of exactly the
;; source files the generator imports, found by walking `use` lines from
;; this module (viewer, glTF and physics modules). Editing play
;; code such as the HUD or weapons keeps the cache; editing anything the
;; generator reaches regenerates. Without sources on disk the executable
;; stands in. NY_MUSEUM_CACHE=0 turns it off.
module core.os.render.viewer.museum.session(generate,prepare,load,cache_key)
use core.math.parse.3d.gltf.load as gltf
use core
use core.math.parse.3d.gltf.builder as gb
use core.math.parse.3d.gltf.compose as compose
use core.math.parse.3d.gltf.source as source
use core.os.render.viewer.museum.author as author
use core.os.render.viewer.player.rig as rig
use core.os.render.viewer.diagnostics.gltf.probes as probes
use core.os.render.viewer.diagnostics.gltf.stress as stress
use core.os.render.viewer.engine.assets.museum as route
use core.os (file_read,file_write,file_exists,file_rename,file_remove)
use core.os.path as path
use core.os.fs as fs
use core.os.sys as sys
use core.math.hash as digest
use core.common as cmn
use core.str (str_slice,split,startswith,find,parse_int)

;; Raise when the encoded layout changes without a source file changing.
def int CACHE_EDITION=1

fn _stamp(str file) str {
   "Size and mtime (with nanoseconds) of `file`, following links; empty when missing."
   def ptr info=malloc(256)
   if !info { return "" }
   defer { free(info) }
   mut number=332
   #aarch64 { number=291 } #endif
   if sys.syscall(number,-100,file,0,2047,info)!=0 { return "" }
   to_str(load64_i(info,40))+"."+to_str(load64_i(info,112))+"."+to_str(load32(info,120))
}

fn _stamp_dir(str dir,str ext) str {
   mut str out=""
   if dir=="" || !fs.is_dir(dir) { return out }
   for name in fs.list_dir(dir) {
      def str n=to_str(name)
      if n.len<ext.len || str_slice(n,n.len-ext.len,n.len)!=ext { continue }
      out=out+n+"="+_stamp(path.join(dir,n))+";"
   }
   out
}

def list _walk_prefixes=["core.os.render.viewer.",
   "core.math.parse.3d.","core.math.physics."]

fn _module_file(str root,str mod_name) str {
   def str rel=to_str(mod_name).replace(".","/")
   def str file=path.join(root,rel+".ny")
   if fs.is_file(file) { return file }
   def str sub=path.join(root,path.join(rel,"mod.ny"))
   fs.is_file(sub) ? sub : ""
}

fn _uses(str file) list {
   "Modules named on `use` lines of `file` that fall under _walk_prefixes."
   mut list out=[]
   mut str text=""
   match file_read(file) { ok(t) -> { text=t } err(e) -> { _=e } }
   ;; `use` lines open a module; stop at the first function.
   def int body=find(text,"\nfn ")
   if body>0 { text=str_slice(text,0,body) }
   for line in split(text,"\n") {
      if !startswith(line,"use ") { continue }
      mut str name=str_slice(line,4,line.len)
      def int space=find(name," ")
      if space>0 { name=str_slice(name,0,space) }
      def int paren=find(name,"(")
      if paren>0 { name=str_slice(name,0,paren) }
      mut bool inside=false
      for prefix in _walk_prefixes { if startswith(name,prefix) { inside=true } }
      if inside { out=out.append(name) }
   }
   out
}

fn _stamp_ns(str stamp) int {
   "Numeric mtime in nanoseconds from a `_stamp` size.seconds.nanos string."
   def int dot1=find(stamp,".")
   if dot1<0 { return 0 }
   def str rest=str_slice(stamp,dot1+1,stamp.len)
   def int dot2=find(rest,".")
   if dot2<0 { return 0 }
   def int sec=parse_int(str_slice(rest,0,dot2),10)
   def int ns=parse_int(str_slice(rest,dot2+1,rest.len),10)
   sec*1000000000+ns
}

fn _closure_stamps(str root) dict {
   "Stamp every generator source file reachable by `use` from this module."
   mut list queue=["core.os.render.viewer.museum.session"]
   mut dict seen={}
   mut str out=""
   mut int newest=0
   mut int i=0
   while i<queue.len {
      def str mod_name=to_str(queue[i])
      i+=1
      def str file=_module_file(root,mod_name)
      if file=="" { continue }
      def str stamp=_stamp(file)
      def int stamp_ns=_stamp_ns(stamp)
      if stamp_ns>newest { newest=stamp_ns }
      out=out+mod_name+"="+stamp+";"
      for name in _uses(file) {
         if seen.contains(name) { continue }
         seen[name]=true
         queue=queue.append(name)
      }
   }
   {"text":out,"newest":newest}
}

fn cache_key(str spec,bool live_ground) str {
   "Digest of every input of a generated scene; empty when it cannot be formed."
   def str models=author.model_root()
   if models=="" { return "" }
   def str root=path.dirname(path.dirname(path.dirname(models)))
   mut str text="museum-glb-"+to_str(CACHE_EDITION)+"|"+spec+"|"+(live_ground ? "1" : "0")
   ;; Hall layout changes authored geometry and miniature world transforms.
   ;; Hash the effective toggle so equivalent spellings share one cache entry.
   text=text+"|compact:"+(cmn.env_toggle("NY_MUSEUM_COMPACT",true) ? "1" : "0")
   ;; The merge and the room partitions change the authored nodes too.
   text=text+"|merge:"+(cmn.env_falsey("NY_MUSEUM_MERGE") ? "0" : "1")+"|rooms:"+(cmn.env_falsey("NY_MUSEUM_ROOMS") ? "0" : "1")
   text=text+"|models:"+_stamp_dir(models,".glb")
   def dict walked=_closure_stamps(root)
   def str sources=to_str(walked.get("text",""))
   def int newest=int(walked.get("newest",0))
   def str exe=_stamp("/proc/self/exe")
   ;; Without the sources (an installed build), the executable is the code.
   ;; When a source file is newer than this executable, the running binary is
   ;; stale: include its own stamp so it cannot write a scene under the fresh
   ;; source key and poison the rebuilt binary's cache entry.
   mut str code="exe="+exe
   if sources.len>0 {
      code=sources
      if exe=="" || newest>_stamp_ns(exe) { code=sources+"|exe="+exe }
   }
   text=text+"|"+code
   digest.sha256_hex(text)
}

fn _cache_slug(str spec) str { spec==route.chamber ? "chamber" : (spec==route.lab ? "lab" : (spec==route.pieces ? "pieces" : "park")) }

fn _cached(str spec,bool live_ground) dict {
   "Cached blob for this exact input set, or {key} to store under after generating."
   if !(spec==route.park || spec==route.pieces || spec==route.chamber || spec==route.lab) || cmn.env_falsey("NY_MUSEUM_CACHE") { return {} }
   def str key=cache_key(spec,live_ground)
   if key.len<16 { return {} }
   def str dir=path.join(path.cache_dir(),"museum")
   def str file=path.join(dir,_cache_slug(spec)+"-"+str_slice(key,0,16)+".glb")
   if file_exists(file) {
      match file_read(file) {
         ok(blob) -> { if blob.len>20 { return {"key":key,"file":file,"blob":blob} } }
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
   def str part=file+".part"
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
      if n!=prefix && n.len>slug.len && str_slice(n,0,slug.len+1)==slug+"-" { _=file_remove(path.join(dir,n)) }
   }
}

fn generate(str spec,bool live_ground=false) dict {
   if !route.is_scene(spec) { return {"error":"Unknown generated Museum scene"} }
   mut bytes blob=bytes(0)
   if spec==route.park || spec==route.pieces || spec==route.chamber || spec==route.lab {
      def dict slot=_cached(spec,live_ground)
      if slot.contains("blob") {
         if cmn.env_truthy("NY_SCENE_STAGE_TRACE") { print("[scene:stage] cache hit",slot["file"]) }
         return {"name":route.title(spec),"blob":slot["blob"]}
      }
      def dict model=author.create("",{"chamber":spec==route.chamber,"lab":spec==route.lab,"live_ground":live_ground,"merge":spec!=route.pieces})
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
