;; Build service for the targets a project declares. One JSON request per line
;; on stdin, one JSON reply per line on stdout.
;;
;;   ny core/comp/tools/project/serve.ny MANIFEST --out DIR [--compiler NY-FULL]
;;      [--jobs 1..16] [--once]
;;
;; {} builds everything, {"targets":["game"]} a part, {"force":true} skips
;; reuse. One service owns one output folder. Requests only pick declared
;; targets and never carry compiler flags. A target without a source is a
;; group of inputs others can depend on. Linux object targets declare
;; "object":true and export freestanding Ny kernels as ny_fn_NAME.
module core.comp.tools.project.serve()
use core
use core.str as str
use core.os (getcwd,environ,file_read,file_write,file_rename,file_remove,exit,ticks,msleep,IS_WINDOWS)
use core.os.fs as fs
use core.os.io as io
use core.os.path as ospath
use core.math.hash (sha256_hex)
use core.math.parse.data.json (json_try_decode,json_encode)
use core.comp.tools.project.files as files

#windows {
   extern "" {
      fn _enter(str path) i32 as "_chdir"
      fn _put_env(str key,str value) i32 as "_putenv_s"
   }
} #else {
   extern "" {
      fn _enter(str path) i32 as "chdir"
      fn _set_env(str key,str value,i32 replace) i32 as "setenv"
   }
} #endif
mut str _root=""
mut str _manifest=""
mut str _compiler=""
mut str _out=""
mut str _surroundings=""
mut int _workers=2

fn _export(str key,str value) {
   #windows { _=_put_env(key,value) } #else { _=_set_env(key,value,1) } #endif
}

fn _artifact(str name,bool object) str {
   _out+"/"+name+(object ? ".o" : IS_WINDOWS ? ".exe" : "")
}

fn _canon(any v) str {
   ;; One spelling per value, whatever order its keys arrived in.
   if is_dict(v) {
      mut list parts=[]
      for k in sorted(v.keys()) { parts=parts.append(json_encode(to_str(k))+":"+_canon(v.get(k,nil))) }
      return "{"+str.join(parts,",")+"}"
   }
   if is_list(v) {
      mut list parts=[]
      for x in v { parts=parts.append(_canon(x)) }
      return "["+str.join(parts,",")+"]"
   }
   json_encode(v)
}

fn _key(any v) str { sha256_hex(_canon(v)) }

fn _words(any v,str why) {
   if !is_list(v) { panic(why) }
   for x in v { if !is_str(x) { panic(why) } }
}

fn _is_flag(any v) bool { type(v)=="bool" }

fn _config() dict {
   def r=file_read(_manifest)
   if !is_ok(r) { panic("cannot read the manifest") }
   def dict parsed=json_try_decode(unwrap(r))
   if !bool(parsed["ok"]) { panic("manifest: "+to_str(parsed["error"])) }
   def any config=parsed["value"]
   if !is_dict(config) || config.len==0 || config.len>1024 { panic("expected 1..1024 targets") }
   for name in config.keys() {
      def str n=to_str(name)
      def any spec=config.get(name,nil)
      mut bool good=n.len>0 && n.len<=80 && is_dict(spec)
      for i in range(n.len) {
         def int c=load8(n,i)
         if !((c>=48 && c<=57) || (c>=65 && c<=90) || (c>=97 && c<=122) || c==45 || c==95) { good=false }
      }
      if !good { panic("invalid target "+n) }
      for field in spec.keys() {
         def str f=to_str(field)
         if f!="source" && f!="inputs" && f!="deps" && f!="lto" && f!="object" { panic(n+": unknown setting "+f) }
      }
      if spec.contains("source") && !is_str(spec.get("source",nil)) { panic(n+": invalid source") }
      if !_is_flag(spec.get("lto",false)) { panic(n+": lto must be boolean") }
      if !_is_flag(spec.get("object",false)) { panic(n+": object must be boolean") }
      if spec.get("object",false) {
         #linux { } #else { panic(n+": reusable objects require the Linux ELF linker") } #endif
         if !spec.contains("source") || spec.get("lto",false) { panic(n+": object requires a source and no LTO") }
      }
      _words(spec.get("deps",[]),n+": invalid deps")
      _words(spec.get("inputs",[]),n+": invalid inputs")
   }
   config
}

fn _visit(dict config,str name,dict state,list order) list {
   ;; Dependencies first. State 1 is being visited, 2 is done.
   def str at=to_str(state.get(name,"new"))
   if at=="done" { return order }
   if at=="open" { panic("dependency cycle at "+name) }
   if !config.contains(name) { panic("unknown target "+name) }
   state[name]="open"
   mut list next=order
   for d in config.get(name,{}).get("deps",[]) { next=_visit(config,to_str(d),state,next) }
   state[name]="done"
   next.append(name)
}

fn _tools() str {
   mut str sums=""
   def str home=ospath.dirname(_compiler)
   for f in [_compiler,home+"/core.ny",home+"/core.bc",home+"/libnytrixrt.so"] { sums=sums+to_str(f)+"="+files.digest(to_str(f))+"\n" }
   sha256_hex(sums+_surroundings+_root+"ny-build-v3")
}

fn _snapshot(dict spec) dict {
   mut list paths=spec.get("inputs",[])
   if spec.contains("source") { paths=paths.append(spec.get("source","")) }
   def dict sums={}
   for p in paths {
      def str name=to_str(p),why=files.safe(_root,name)
      def str path=_root+"/"+name
      if why!="" { panic(why) }
      if str.startswith(path,_out+"/") || !fs.is_file(path) { panic("invalid input "+name) }
      sums[name]=files.digest(path)
   }
   sums
}

fn _current(dict sums) bool {
   for p in sums.keys() { if files.digest(to_str(p))!=to_str(sums.get(p,"")) { return false } }
   true
}

fn _cached(str name,str signature,bool object) bool {
   def str exe=_artifact(name,object),stamp=_out+"/"+name+".json"
   if !fs.is_file(stamp) || !fs.is_file(exe) || files.size(exe)<=0 { return false }
   if !object && !files.runnable(exe) { return false }
   def dict r=json_try_decode(files.text(stamp))
   if !bool(r["ok"]) || !is_dict(r["value"]) { return false }
   def any sums=r["value"].get("inputs",nil)
   is_dict(sums) && sums.len>0 && to_str(r["value"].get("key",""))==_key([signature,files.digest(exe),sums]) && _current(sums)
}

fn _launch(str name,dict spec,str stage,list objects) dict {
   def str work=stage+"/"+name,cache=_out+"/"+name+".cache"
   if files.is_link(cache) { panic(name+": symlink in cache") }
   files.make_dirs(cache)
   files.make_dirs(work)
   ;; Isolate the persistent incremental graph between targets.
   _export("NYTRIX_CACHE_DIR",cache)
   _export("NYTRIX_INCREMENTAL_INPUTS",work+"/inputs")
   if !is_ok(file_write(work+"/began","")) { panic("cannot write "+work) }
   mut list line=[_compiler,"--run=none","-O2"]
   if spec.get("object",false) {
      return files.start(line+["-no-std","--emit=obj="+work+"/unit.o",_root+"/"+to_str(spec["source"])],600)
   }
   if objects.len>0 {
      ;; Keep paths in a single argv element, even for projects with spaces.
      line=line.append("-L"+_out)
      for item in objects { line=line.append("-l:"+to_str(item)+".o") }
   }
   if bool(spec.get("lto",false)) { line=line.append("--opt=lto") }
   files.start(line+["-o",work+"/program",_root+"/"+to_str(spec["source"])],600)
}

fn _collect(str name,dict job,str signature,str stage,bool object) dict {
   ;; Checks a finished compile and moves the program into place.
   def dict r=files.finish(job)
   def str work=stage+"/"+name
   if object && bool(r["ok"]) {
      ;; Every kernel object has a synthetic rt_main. Keep that stub private
      ;; so the executable owns the sole public runtime entry point.
      def local=files.run(["objcopy","--localize-symbol=rt_main",work+"/unit.o",work+"/program"],60)
      if !local["ok"] { panic(name+": cannot prepare object: "+to_str(local["stdout"])) }
      def symbols=files.run(["nm","-g","--defined-only",work+"/program"],60)
      if !symbols["ok"] || !str.str_contains(to_str(symbols["stdout"])," T ny_fn_") {
         panic(name+": expected a freestanding Ny kernel with exported functions")
      }
   }
   ;; The Windows compiler adds the suffix itself.
   def str made=fs.is_file(work+"/program") ? work+"/program" : work+"/program.exe"
   if !bool(r["ok"]) || !fs.is_file(made) {
      def str said=to_str(r["stdout"])
      panic(name+": "+str._substr(said,said.len>4096 ? said.len-4096 : 0,said.len))
   }
   def dict sums={}
   if fs.is_file(work+"/inputs") {
      def str report=files.text(work+"/inputs")
      mut list paths=[]
      mut int from=0
      for i in range(report.len+1) {
         if i<report.len && load8(report,i)!=0 { continue }
         if i>from {
            def str p=str._substr(report,from,i)
            paths=paths.append(ospath.is_abs(p) ? p : _root+"/"+p)
         }
         from=i+1
      }
      if paths.len>0 {
         def dict late=files.run(["find"]+paths+["-prune","-newer",work+"/began"],60)
         if str.strip(to_str(late["stdout"]))!="" && bool(late["ok"]) { panic(to_str(str.split(to_str(late["stdout"]),"\n")[0])+" changed during compilation") }
         ;; Without that check nothing proves which text was compiled, so the
         ;; result is used but never reused.
         if bool(late["ok"]) { for p in paths { sums[to_str(p)]=files.digest(to_str(p)) } }
      }
   }
   def str sum=_key([signature,files.digest(made),sums])
   if files.is_link(_artifact(name,object)) || !is_ok(file_rename(made,_artifact(name,object))) { panic(name+": cannot replace the program") }
   {"inputs":sums,"key":sum}
}

fn _build(any request) str {
   def int began=ticks()
   if !is_dict(request) { panic("expected targets and optional force") }
   for k in request.keys() { if to_str(k)!="targets" && to_str(k)!="force" { panic("expected targets and optional force") } }
   if !_is_flag(request.get("force",false)) { panic("force must be a boolean") }
   def bool force=bool(request.get("force",false))
   _words(request.get("targets",[]),"targets must be a list of names")
   def dict config=_config()
   def list asked=request.get("targets",[])
   mut list order=[]
   def dict seen={}
   for name in(asked.len>0 ? asked : sorted(config.keys())) { order=_visit(config,to_str(name),seen,order) }
   def str tools=_tools()
   def dict before={},keys={}
   for name in order { before[to_str(name)]=_snapshot(config.get(name,{})) }
   def dict links={}
   def str stage=files.scratch(_out)
   def dict states={},stamps={},running={},over={}
   mut str wrong=""
   while (over.len<order.len && wrong=="") || running.len>0 {
      mut bool moved=false
      for n in order {
         def str name=to_str(n)
         def dict spec=config.get(name,{})
         def bool object=bool(spec.get("object",false))
         if running.contains(name) {
            if !files.done(running.get(name,{})) { continue }
            def dict job=running.get(name,{})
            running.delete(name)
            moved=true
            try {
               stamps[name]=_collect(name,job,to_str(keys[name]),stage,object)
               if object { keys[name]=_key([keys[name],files.digest(_artifact(name,true))]) }
               states[name]="built" over[name]=true
            } catch e { if wrong=="" { wrong=to_str(e) } }
         } elif !over.contains(name) && wrong=="" {
            mut bool ready=true
            for d in spec.get("deps",[]) { if !over.contains(d) { ready=false } }
            if !ready || (spec.contains("source") && running.len>=_workers) { continue }
            ;; Finalize keys after dependencies finish. Changed implicit
            ;; imports can change an object's bytes without changing its source.
            mut list below=[],objects=[]
            for d in spec.get("deps",[]) {
               below=below.append(keys.get(d,""))
               for dep in links.get(d,[]) {
                  if !objects.contains(dep) { objects=objects.append(dep) }
               }
            }
            if object { objects=objects.append(name) }
            links[name]=objects
            keys[name]=_key([tools,spec,before.get(name,{}),below])
            if !spec.contains("source") { over[name]=true moved=true }
            elif running.len<_workers {
               moved=true
               try {
                  if files.is_link(_artifact(name,object)) || files.is_link(_out+"/"+name+".json") { panic(name+": symlink in output") }
                  if !force && _cached(name,to_str(keys[name]),object) {
                     if object { keys[name]=_key([keys[name],files.digest(_artifact(name,true))]) }
                     states[name]="cached" over[name]=true
                  } else { running[name]=_launch(name,spec,stage,objects) }
               } catch e { if wrong=="" { wrong=to_str(e) } }
            }
         }
      }
      if !moved { msleep(4) }
   }
   if wrong!="" { panic(wrong) }
   mut bool same=tools==_tools() && _canon(_config())==_canon(config)
   for name in order { if same && _canon(_snapshot(config.get(name,{})))!=_canon(before.get(name,{})) { same=false } }
   for name in stamps.keys() { if same && !_current(stamps.get(name,{})["inputs"]) { same=false } }
   if !same { panic("inputs changed during build, retry") }
   for name in stamps.keys() {
      def str made=stage+"/"+to_str(name)+".json"
      if !is_ok(file_write(made,_canon(stamps.get(name,{})))) || !is_ok(file_rename(made,_out+"/"+to_str(name)+".json")) { panic("cannot write a stamp") }
   }
   "{\"ms\":"+to_str((ticks()-began)/1000000)+",\"ok\":true,\"targets\":"+_canon(states)+"}"
}

fn _answer(str line) str {
   mut str reply=""
   try {
      def dict r=json_try_decode(line)
      if !bool(r["ok"]) { panic(to_str(r["error"])) }
      reply=_build(r["value"])
   } catch e { reply="{\"error\":"+json_encode(to_str(e))+",\"ok\":false}" }
   files.tidy()
   reply
}

fn _whole(str path) str {
   ;; Absolute and without a trailing slash.
   ospath.normalize(ospath.is_abs(path) ? path : getcwd()+"/"+path)
}

fn _claim() {
   if !fs.is_file(_manifest) { files.fail("cannot read the manifest "+_manifest) }
   if !files.runnable(_compiler) { files.fail("no compiler at "+_compiler) }
   if files.is_link(_out) { files.fail("the output folder cannot be a symlink") }
   files.make_dirs(_out)
   def str owner=_out+"/.ny-build"
   if files.is_link(owner) || (!files.taken(owner) && fs.list_dir(_out).len>0) { files.fail("use a dedicated empty output directory") }
   if !files.taken(owner) { _=file_write(owner,_manifest) }
   if files.text(owner)!=_manifest { files.fail("output belongs to another project") }
}

fn _main() {
   def list words=files.arguments()
   mut str given=""
   mut int at=0
   while at<words.len {
      def str w=to_str(words[at])
      if w=="--out" || w=="--compiler" || w=="--jobs" { at+=1 }
      elif str.startswith(w,"-") {
         if w!="--once" && !str.startswith(w,"--out=") && !str.startswith(w,"--compiler=") && !str.startswith(w,"--jobs=") { files.fail("unexpected argument "+w) }
      } elif given=="" { given=w }
      else { files.fail("unexpected argument "+w) }
      at+=1
   }
   def list outs=files.option(words,"--out"),with=files.option(words,"--compiler"),many=files.option(words,"--jobs")
   if given=="" || outs.len!=1 { files.fail("usage: serve.ny MANIFEST --out DIR [--compiler NY-FULL] [--jobs 1..16] [--once]") }
   if many.len>0 { _workers=str.atoi(to_str(many[0])) }
   if _workers<1 || _workers>16 { files.fail("--jobs is 1 to 16") }
   _manifest=_whole(given)
   _root=ospath.dirname(_manifest)
   _out=_whole(to_str(outs[0]))
   _compiler=_whole(with.len>0 ? to_str(with[0]) : "build/release/ny-full")
   _claim()
   ;; Before the service changes any of them itself.
   mut list set=[]
   for item in environ() {
      ;; The service enters the project folder itself, so what a shell notes
      ;; about where it was started, or the launcher about hot reload, says
      ;; nothing about the result.
      def str key=to_str(str.split(to_str(item),"=")[0])
      if key!="PWD" && key!="OLDPWD" && key!="SHLVL" && key!="_" && !str.startswith(key,"NYTRIX_HOT_") { set=set.append(to_str(item)) }
   }
   _surroundings=str.join(sorted(set),"\n")
   _=_enter(_root)
   _export("NYTRIX_INCREMENTAL","1")
   _export("NYTRIX_AOT_CACHE","0")
   def dict wire={"in":1,"out":0}
   if files.flag(words,"--once") {
      def str reply=_answer("{}")
      _=io.sendline(wire,reply)
      if !str.str_contains(reply,"\"ok\":true") { exit(1) }
   } else {
      mut str line=io.recv_line(wire)
      while line.len>0 {
         _=io.sendline(wire,_answer(line))
         line=io.recv_line(wire)
      }
   }
}

#main { _main() }
