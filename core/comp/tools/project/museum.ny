;; Builds only the parts of the Museum that changed. Never starts the game.
;;
;;   ny core/comp/tools/project/museum.ny lab|scene|player|game [--out DIR]
;;      [--compiler NY-FULL] [--force]
;;
;;   lab     player and baked scene
;;   scene   baked scene, for work on its geometry
;;   player  player with the baked scene, for work on play
;;   game    everything generated at start, all worlds
;;
;; Run it from the repository. A part is rebuilt when the compiler, a
;; module it imports, a model or an NY setting differs from its receipt.
module core.comp.tools.project.museum(sources)
use core
use core.str as str
use core.os (getcwd,environ,file_read,file_write,file_rename,file_exists,ticks,IS_WINDOWS)
use core.os.fs as fs
use core.os.path as ospath
use core.math.hash (sha256_hex)
use core.math.parse.data.json (json_try_decode,json_encode)
use core.comp.tools.project.files as files

def str HOME="core.os.render.viewer.play.museum."
mut str _out=""
mut str _compiler=""

fn _path(str name) str {
   def str rel=str.str_replace(name,".","/")
   if fs.is_file(rel+".ny") { return rel+".ny" }
   if fs.is_file(rel+"/mod.ny") { return rel+"/mod.ny" }
   ;; Font modules kept their public names when their parser moved.
   if str.startswith(name,"core.os.ui.font.") {
      def str moved="core/math/parse/font/"+str._substr(name,16,name.len)+".ny"
      if fs.is_file(moved) { return moved }
   }
   files.fail("unresolved module "+name+", cannot tell when to rebuild",1)
   ""
}

fn _imports(str text) list {
   mut list found=[]
   for line in str.split(text,"\n") {
      def str l=str.strip(to_str(line))
      if !str.startswith(l,"use core") { continue }
      mut int end=4
      while end<l.len {
         def int c=load8(l,end)
         if !(c==46 || c==95 || (c>=48 && c<=57) || (c>=65 && c<=90) || (c>=97 && c<=122)) { break }
         end+=1
      }
      found=found.append(str._substr(l,4,end))
   }
   found
}

fn sources(str entry) dict {
   "Every module `entry` reaches, as path and digest."
   def dict seen={}
   mut list todo=[entry]
   while todo.len>0 {
      mut list next=[]
      for m in todo {
         def str name=to_str(m)
         if seen.contains(name) { continue }
         def str path=_path(name),text=files.text(path)
         seen[name]=path+" "+sha256_hex(text)
         for i in _imports(text) { if !seen.contains(to_str(i)) { next=next.append(i) } }
      }
      todo=next
   }
   seen
}

fn _tree(str folder,dict sums) {
   for e in fs.list_dir(folder) {
      def str p=folder+"/"+to_str(e)
      if fs.is_dir(p) { _tree(p,sums) } else { sums[p]=files.digest(p) }
   }
}

fn _inputs(str part) dict {
   ;; Everything the result depends on, by name.
   mut dict sums={}
   if part=="scene" {
      sums["pack"]=files.digest(_program("pack"))
      _tree("etc/assets/models",sums)
   } else {
      sums=sources(HOME+part)
      def str home=ospath.dirname(_compiler)
      for f in [_compiler,home+"/core.ny",home+"/core.bc",home+"/libnytrixrt.so"] { sums[to_str(f)]=files.digest(to_str(f)) }
   }
   for item in environ() {
      def str e=to_str(item),k=to_str(str.split(e,"=")[0])
      if str.startswith(k,"NYTRIX_HOT_") { continue }
      if str.startswith(k,"NYTRIX_") || str.startswith(k,"NY_") || k=="PATH" || k=="CC" || k=="CFLAGS" || k=="LDFLAGS" || k=="LD_LIBRARY_PATH" { sums["env "+k]=e }
   }
   sums
}

fn _key(dict sums) str {
   mut list rows=["museum-1"]
   for k in sorted(sums.keys()) {
      def str v=sums.get(k,"")
      rows=rows.append(to_str(k)+" "+v)
   }
   sha256_hex(str.join(rows,"\n"))
}

fn _differs(dict a,dict b) str {
   for k in b.keys() {
      def str x=a.get(k,""),y=b.get(k,"")
      if x!=y { return to_str(k) }
   }
   for k in a.keys() { if !b.contains(k) { return to_str(k) } }
   ""
}

fn _program(str part) str { _out+"/"+part+(IS_WINDOWS ? ".exe" : "") }

fn _product(str part) str { part=="scene" ? _out+"/lab.glb" : _program(part) }

fn _seconds(int since) str {
   def int ms=(ticks()-since)/1000000
   to_str(ms/1000)+"."+to_str(ms%1000/100)+to_str(ms%100/10)+" s"
}

fn _whole_glb(str path) bool {
   def str data=files.text(path)
   data.len>=20 && load32(data,0)==0x46546c67 && load32(data,4)==2 && load32(data,8)==data.len
}

fn _build(str part,bool force,bool again=false) {
   def int began=ticks()
   def str product=_product(part),receipt=_out+"/"+part+".json"
   def dict before=_inputs(part)
   def str key=_key(before)
   if !force && !files.is_link(product) && fs.is_file(product) && fs.is_file(receipt) {
      def dict r=json_try_decode(files.text(receipt))
      if bool(r["ok"]) && is_dict(r["value"]) && to_str(r["value"].get("key",""))==key &&
      to_str(r["value"].get("product",""))==files.digest(product) {
         print(part+" unchanged  "+_seconds(began))
         return
      }
   }
   ;; The last working product stays until the new one is complete.
   def str stage=files.scratch(_out),made=stage+"/"+ospath.basename(product)
   def list line=part=="scene" ? [_program("pack"),"--export-lab",made] :
   [_compiler,"-O2","--run=none","-o",made,_path(HOME+part)]
   def dict r=files.run(line,1200)
   if !bool(r["ok"]) || !fs.is_file(made) { print(to_str(r["stdout"])) files.fail(part+" failed, the previous build is kept",1) }
   if part=="scene" && !_whole_glb(made) { files.fail("invalid Lab GLB",1) }
   def str changed=_differs(before,_inputs(part))
   if changed!="" {
      files.tidy()
      if again { files.fail(changed+" changed again, the previous build is kept",1) }
      print(changed+" changed during the build, trying "+part+" again")
      _build(part,force,true)
      return
   }
   def str sum=files.digest(made)
   if !is_ok(file_rename(made,product)) || !is_ok(file_write(stage+"/receipt","{\"key\":\""+key+"\",\"product\":\""+sum+"\"}")) ||
   !is_ok(file_rename(stage+"/receipt",receipt)) { files.fail("cannot write "+product,1) }
   files.tidy()
   print(part+" built  "+_seconds(began)+"  "+product)
}

fn _main() {
   def list words=files.arguments()
   def list outs=files.option(words,"--out"),with=files.option(words,"--compiler")
   mut str target=""
   mut int at=0
   while at<words.len {
      def str w=to_str(words[at])
      if w=="--out" || w=="--compiler" { at+=1 }
      elif !str.startswith(w,"-") && target=="" { target=w }
      elif w!="--force" && !str.startswith(w,"--out=") && !str.startswith(w,"--compiler=") { files.fail("unexpected argument "+w) }
      at+=1
   }
   mut list parts=[]
   match target {
      "lab" -> { parts=["pack","scene","lab_player"] }
      "scene" -> { parts=["pack","scene"] }
      "player" -> { parts=["lab_player"] }
      "game" -> { parts=["game"] }
      _ -> { files.fail("usage: museum.ny lab|scene|player|game [--out DIR] [--compiler NY-FULL] [--force]") }
   }
   def str here=getcwd()
   _out=outs.len>0 ? to_str(outs[0]) : "build/museum"
   if !ospath.is_abs(_out) { _out=here+"/"+_out }
   _compiler=with.len>0 ? to_str(with[0]) : "build/release/ny-full"
   if !ospath.is_abs(_compiler) { _compiler=here+"/"+_compiler }
   if !files.runnable(_compiler) { files.fail("no compiler at "+_compiler) }
   if !file_exists("core/mod.ny") && !fs.is_dir("core/os/render/viewer") { files.fail("run this from the repository") }
   files.make_dirs(_out)
   for p in parts { _build(to_str(p),files.flag(words,"--force")) }
   if target=="lab" { print("NY_LAB_GLB='"+_product("scene")+"' '"+_program("lab_player")+"'") }
}

#main { _main() }
