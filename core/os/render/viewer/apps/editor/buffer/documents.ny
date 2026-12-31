;; Shared document identity and presentation. The editor remains the only
;; owner of buffer text, cursor state, undo history and preview mode.
module core.os.render.viewer.apps.editor.buffer.documents(source_path, label, icon, snapshot, index_for, live_preview, picker_rows)
use core
use core.str as str
use core.os.path as path
use core.math.parse.syntax as syntax
use core.os.render.viewer.graphics.gpu.shader as shader
use core.os.render.viewer.apps.editor.project as project
use core.os.render.viewer.apps.editor.buffer.session as session

fn source_path(dict b) str {
   def file=to_str(b.get("path",""))
   file!="" ? file : to_str(b.get("source_path",""))
}

fn label(dict b) str {
   (b.get("dirty",false) ? "* " : "")+to_str(b.get("name","buffer"))
}

mut dict _icon_cache = dict(64)

fn _icon_value(str name, str raw_kind) str {
   def kind=raw_kind!="" ? raw_kind : project.file_kind(name)
   def ext=str.lower(path.extname(name))
   if kind=="term" || kind=="terminal" { return "terminal" }
   if kind=="diff" { return "git_branch" }
   if ext==".ny" || ext==".nyt" { return "nytrix" }
   if ext==".c" || ext==".h" { return "nyc" }
   match kind {
      "code" -> "file_code"
      "doc" -> "text_file"
      "data" -> "dict"
      "image" -> "image"
      "model" -> "file_3d"
      "shader" -> "asset_material"
      "font" -> "str"
      "audio" -> "sound"
      "video" -> "play"
      "archive" -> "package"
      "binary" -> "compiler"
      _ -> "file"
   }
}

fn icon(dict b) str {
   if b.get("dir",false) { return "folder" }
   def name=to_str(b.get("name",""))
   def raw=b.get("kind",nil)
   def str raw_kind=is_str(raw) ? to_str(raw) : ""
   def hit=_icon_cache.get(name,nil)
   if is_list(hit) && to_str(hit.get(0,""))==raw_kind { return to_str(hit.get(1,"")) }
   def result=_icon_value(name, raw_kind)
   if _icon_cache.len < 4096 { _icon_cache[name]=[raw_kind,result] }
   result
}

fn live_preview(str file) bool {
   file!="" && (syntax.detect_language(file)=="markdown" || shader.stage_for_path(file)=="frag")
}

fn snapshot(list buffers) dict {
   ;; Export only presentation data, never a copy of the buffer or its text.
   mut list items=[]
   def paths=dict(buffers.len)
   mut i=0
   for b in buffers {
      def file=session.file_identity(source_path(b))
      items=items.append({"index":i,"name":to_str(b.get("name","buffer")),
            "label":label(b),"icon":icon(b),"path":file,"dirty":bool(b.get("dirty",false)),
            "readonly":bool(b.get("readonly",false)),"preview":live_preview(file)})
      ;; Match session.buffer_index_for_path's first-open-buffer semantics.
      for source in [b.get("path",""),b.get("source_path","")] {
         def identity=session.file_identity(to_str(source))
         if identity!="" && !paths.contains(identity) { paths[identity]=i }
      }
      i+=1
   }
   {"items":items,"paths":paths}
}

fn index_for(dict snapshot,str file) int {
   if file=="" { return -1 }
   def dict paths=snapshot.get("paths",{})
   def identity=session.file_identity(file)
   paths.contains(identity) ? int(paths.get(identity,-1)) : -1
}

fn picker_rows(dict snap,int active) list {
   "A single path-aware buffer inventory for both command pickers."
   def list items=snap.get("items",[])
   mut out=[]
   for pass in range(2) {
      for i in range(items.len) {
         if (pass==0)==(i!=active) {
            def d=items.get(i,{})
            def name=to_str(d.get("label","buffer"))
            def file=to_str(d.get("path",""))
            def flags=d.get("readonly",false) ? "% " : ""
            def detail=file!="" ? file : "Memory buffer"
            out=out.append([flags+name,"buffer:"+to_str(i),i==active ? "current" : "",detail,"buffer"])
         }
      }
   }
   out
}
