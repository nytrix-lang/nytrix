;; Isolated integration probes for the semantic and fixture cache owners.
;;
;;   ny feedback.ny NY_BINARY [small|large|suite|named|argv|packages ...]
;;
;; Every section has its own folder and cache, so sections can run at once.
;; Without a name all of them run in turn. Exit 1 when any fails.
use core
use core.str as str
use core.os (args,exit,file_read,file_write,file_exists,list_dir,getcwd,run_capture,monotonic_ns)

mut str _ny=""
mut str _cache=""
mut str _work=""

fn _fail(str why) any {
   if _work!="" { _=run_capture("rm",["-rf",_work],nil,false) }
   print("FAILED "+why)
   exit(1)
}

fn _run(list words,bool fail=false,str contains="",list settings=[]) str {
   ;; One ny command. A crash or a timeout is never an accepted failure.
   mut list line=["NO_COLOR=1","NY_UI_HEADLESS=1","NY_UI_BACKEND=none","NYTRIX_TEST_USE_STD_BC=0","NYTRIX_CACHE_DIR="+_cache]
   for s in settings { line=line.append(to_str(s)) }
   for w in ["timeout","90",_ny] { line=line.append(w) }
   for w in words { line=line.append(to_str(w)) }
   def int start=monotonic_ns()
   def dict r=run_capture("env",line,nil,false)
   def int ms=(monotonic_ns()-start)/1000000,code=int(r["code"])
   def str out=to_str(r["stdout"])
   if (code>0)!=fail || code<0 || code>=124 || (contains!="" && !str.str_contains(out,contains)) {
      _=_fail(str.join(words," ")+"\n  exit "+to_str(code)+", wanted "+(fail ? "a failure" : "success")+" with '"+contains+"'\n"
         +(out.len>2200 ? slice(out,out.len-2200,out.len) : out))
   }
   if to_str(words[0])=="check" {
      def list said=str.split(str.strip(out),"\n")
      print(to_str(ms)+" ms wall "+to_str(said[said.len-1]))
   }
   out
}

fn _put(str file,str text) any {
   def r=file_write(file,text)
   if !is_ok(r) { _=_fail("cannot write "+file) }
}

fn _get(str file) str {
   def r=file_read(file)
   if !is_ok(r) { _=_fail("cannot read "+file) }
   unwrap(r)
}

fn _sh(list words) any {
   def dict r=run_capture(to_str(words[0]),slice(words,1,words.len),nil,false)
   if !r["ok"] { _=_fail(str.join(words," ")+": "+to_str(r["stdout"])) }
}

fn _check(str d,int modules,int size) any {
   _=_sh(["mkdir",d])
   def str root=d+"/main.ny",leaf=d+"/m0.ny"
   mut str text=""
   for i in range(modules) { text=text+"use \"./m"+to_str(i)+".ny\"\n" }
   _=_put(root,text+"fn root(int x) int { public0(x) }\n")
   for i in range(modules) {
      mut str body=""
      for k in range(size) { body=body+"fn _body"+to_str(i)+"_"+to_str(k)+"(int x) int { x + "+to_str(k)+" }\n" }
      _=_put(d+"/m"+to_str(i)+".ny",body+"fn public"+to_str(i)+"(int x) int { _body"+to_str(i)+"_0(x) }\n")
   }
   def str original=_get(leaf)
   _=_run(["check",root],false,"cache=miss")
   _=_run(["check",root],false,"cache=hit")
   _=_put(leaf,str.str_replace(original,"x + 0","x + 42"))
   _=_run(["check",root],false,"hm-reused="+to_str(modules)+"/"+to_str(modules+1))
   _=_put(leaf,original+"fn added(int y) int { y }\n")
   _=_run(["check",root],false,"hm-reused=0/"+to_str(modules+1))
   if modules>4 { return 0 }
   _=_run(["check","--warn=none",root],false,"cache=miss")
   _=_run(["check",root],false,"cache=miss",["NY_CHECK_TEST_FLAG=changed"])
   mut int spoiled=0
   for f in list_dir(_cache+"/check") {
      if str.endswith(to_str(f),".manifest") { _=_put(_cache+"/check/"+to_str(f),"ny-check-v1 deadbeef 0\ntruncated") spoiled+=1 }
   }
   if spoiled==0 { _=_fail("no cache manifest to damage") }
   _=_run(["check",root],false,"cache=miss")
   _=_put(leaf,original+"fn unused() int { \"wrong\" }\n")
   _=_run(["check",root],true,"E1003")
   _=_put(leaf,original)
   _=_run(["check",root],false,"cache=miss")
   _=_sh(["mv",leaf,d+"/gone.ny"])
   _=_run(["check",root],true,"module not found")
   _=_put(leaf,original)
   _=_run(["check",root])
   _=_put(root,"use \"./m0\"\nfn main() int { public0(1) }\n")
   _=_run(["check",root])
   _=_sh(["mkdir",d+"/m0"])
   _=_put(d+"/m0/mod.ny",original)
   _=_run(["check",root],true,"ambiguous")
   _=_put(root,"use core.os.services (Clock, now)\nfn sample(Clock c) int { now(c) }\nsample()\n")
   _=_run(["check",root],true,"E1004")
   _=_put(root,"use core.os.services as s\ns.now(s.memory())\n")
   _=_run(["check",root],true)
   _=_put(root,"use core.os.services as s\ns.now()\n")
   _=_run(["check",root],true)
   _=_put(root,"use core.os.services as s\ns.manual()\n")
   _=_run(["check",root])
   def str provider=d+"/provider.ny"
   _=_put(provider,"use core.os.services (Clock, now)\nfn sample(Clock c) int { now(c) }\n")
   _=_put(root,"use \"./provider.ny\"\nuse core.os.services as s\nsample(s.manual())\n")
   _=_run(["check",root])
   _=_put(provider,"use core.os.services (Clock, now)\nfn sample(Clock c, int offset) int { now(c) + offset }\n")
   _=_run(["check",root],true,"E1004")
   ;; A helper can gain a host dependency without changing its call sites.
   _=_put(provider,"@pure\nfn hidden() int { 1 }\n")
   def str contract="use \"./provider.ny\"\n@pure\nfn deterministic() int { BODY }\ndeterministic()\n"
   _=_put(root,str.str_replace(contract,"BODY","hidden()"))
   _=_run(["check",root])
   _=_put(provider,"use core.os.time as time\nfn hidden() int { time.monotonic_ns() }\n")
   for call in ["hidden()","def f=hidden f()","def d={\"f\":hidden} d[\"f\"]()"] {
      _=_put(root,str.str_replace(contract,"BODY",call))
      _=_run(["check",root],true,"effect contract violation")
   }
   _=_put(root,"fn identity(x) { x }\nfn unused() int { identity(\"bad\") }\n")
   _=_run(["check",root],true,"E1003")
   _=_put(root,"fn unused() int { \"broken\" }\n")
   _=_run(["check",leaf,root],true,"E1003")
}

fn _shape(str name,str text) str {
   "shape "+name+" {\n  family \"runtime/compiler\"\n  generator \"embedded\"\n  template ny-test-case\n  expect compile_and_run\n  source ny <<'NY'\n"+text+"\nNY\n}\n"
}

fn _changed(str d,int count,int skip,list more=[],bool fail=false,list settings=[]) any {
   mut list words=["test","--changed","--jobs","3"]
   for w in more { words=words.append(w) }
   _=_run(words.append(d),fail,"affected="+to_str(count)+" cached=0 skipped="+to_str(skip),settings)
}

fn _suite(str d) any {
   _=_sh(["mkdir",d])
   def str helper=d+"/helper.nshape",user="use \"./helper.ny\"\nassert(answer() == 7)"
   _=_put(helper,_shape("help","fn answer() int { 7 }"))
   _=_put(d+"/a.nshape",_shape("first",user)+_shape("other","print(42)"))
   _=_put(d+"/b.nshape",_shape("second",user))
   _=_changed(d,4,0)
   _=_changed(d,0,4)
   _=_put(helper,_shape("help","fn answer() int { 3+4 }"))
   _=_changed(d,3,1)
   _=_put(d+"/unused.txt","no imports")
   _=_changed(d,0,4)
   _=_changed(d,4,0,[],false,["NY_VERIFY_SEED=7"])
   _=_changed(d,4,0,["--cold"])
   if !file_exists(_cache+"/test-results.tsv") { _=_fail("no result cache to damage") }
   _=_put(_cache+"/test-results.tsv","corrupt\n")
   _=_changed(d,4,0)
   _=_put(helper,_shape("help","fn answer() int { 8 }"))
   _=_changed(d,3,1,[],true)
   _=_put(helper,_shape("help","fn answer() int { 7 }"))
   _=_changed(d,3,1)
   _=_sh(["mv",helper,d+"/removed.nshape"])
   _=_run(["test","--changed","--jobs","2",d],true)
}

fn _named(str d) any {
   _=_sh(["mkdir",d])
   def str name="quoted test.test.ny",file=d+"/"+name
   _=_put(file,"use core\nuse core.os as os\ntest \"scene\" { assert(os.env(\"NYTRIX_TOOL_ENGINE\")==nil) }\n")
   def list again=["test","--changed","--pattern",name,d]
   _=_run(again,false,"affected=1 cached=0 skipped=0")
   _=_run(again,false,"affected=0 cached=0 skipped=1")
   _=_run(["test","--changed",file],false,"affected=1 cached=0 skipped=0")
   _=_run(["test","--bin",_ny,"--pattern",name,d],false,"1 passed",["NYTRIX_TOOL_ENGINE=test"])
   _=_put(file,"use core\nuse core.verify as v\nuse core.os.time (sleep)\nuse core.verify.runner as vr\n;{ ignored\ntest \"comment\" { }\n};\n"
      +"fn planted(list t) bool { v.pick(t,100) < 13 }\ntest \"prop\" tag \"bug\" { _ = vr.check_property(planted) }\n"
      +"test \"prop extra\" skip \"pending\" { panic(\"not selected\") }\ntest \"budget\" budget 0 { def p = malloc(42) free(p) }\n"
      +"test \"slow\" timeout 1 { _ = sleep(4) }\n")
   if str.str_contains(_run(["test","--list",file],false,"skipped: pending"),":comment") { _=_fail("a commented test was listed") }
   _=_run(["test","-k","missing",file],true,"no matching")
   def str out=_run(["test","--tag","bug","--seed","3","--seeds","2","--trials","2",file],true,"Replay: ny test --replay nv1.3.100.13")
   if str.str_contains(out,"prop extra") { _=_fail("--tag ran an untagged test") }
   _=_run(["test","--replay","nv1.3.100.13",file+":prop"],true,"nv1.3.100.13")
   _=_run(["test","--replay","nv1.3.1.1",file],true,"invalid replay")
   _=_run(["test","-k","budget",file],true,"allocation budget")
   _=_run(["test","-k","slow",file],true,"timeout=1s")
   for wrong in ["test \"dup\" {} test \"dup\" {}","test \"a\" timeout 0 {}","test \"a\" budget -2 {}","test \"a\" tag \"\" {}","test \"a\" {"] {
      _=_put(file,wrong)
      _=_run(["test","--list",file],true,"invalid or duplicate")
   }
}

fn _argv(str d) any {
   _=_sh(["mkdir",d])
   def str dest=d+"/output dir",atoms=d+"/reader's atoms.nshape"
   _=_run(["test","capture-matrix","--dry-run","--out",dest,"--theme","blue green"],false,"blue-green-640x480")
   _=_run(["test","capture-matrix","--dry-run","--out",dest,"--theme","../escape"],true)
   if file_exists(dest) { _=_fail("a dry run made its output folder") }
   def list words=["test","--bin",_ny,"--reader-atoms",atoms]
   _=_put(atoms,"no block")
   _=_run(words,true,"missing 'atoms {' block")
   _=_put(atoms,"atoms {\n    atom quote {\n      source \"use core\\nprint(\\\"it's fine\\\")\"\n      expect \"it's fine\"\n    }\n"
      +"    atom reject {\n      source \"1+*\"\n      diagnostic \"expected expression after dereference\"\n    }\n}")
   _=_run(words,false,"2 passed")
   _=_put(atoms,str.str_replace(_get(atoms),"expected expression","wrong diagnostic"))
   _=_run(words,true,"1 failed")
}

fn _package(str d,str name,str caps,str body) str {
   def str p=d+"/"+name
   _=_sh(["mkdir",p])
   _=_put(p+"/ny.pkg.json","{\"schema\": \"ny.pkg.v1\", \"name\": \""+name+"\", \"version\": \"0.1.0\""+(caps=="" ? "" : ", \"capabilities\": "+caps)+"}")
   if body!="" { _=_put(p+"/mod.ny",body) }
   p
}

fn _packages(str d) any {
   _=_sh(["mkdir",d])
   def str puts="extern fn puts(str s) int\n",back="@callback\nfn cb() int { 1 }\n"
   def str pure=_package(d,"pure_pkg","[]",";; extern fn ignored()\nfn add(int a, int b) int { a + b }\n")
   def str ffi_ok=_package(d,"ffi_ok","[\"ffi\"]",puts)
   def str cb_ok=_package(d,"cb_ok","[\"ffi\", \"callback\"]","extern fn reg(any f) int\n"+back)
   def str ffi_bad=_package(d,"ffi_bad","[]",puts)
   def str cb_bad=_package(d,"cb_bad","[\"ffi\"]",back)
   def str legacy=_package(d,"legacy_pkg","",puts)
   for p in [pure,ffi_ok,cb_ok] { _=_run(["pkg","audit",p],false,"audit ok") }
   _=_run(["pkg","audit",ffi_bad],true,"\"ffi\"")
   _=_run(["pkg","audit",cb_bad],true,"\"callback\"")
   _=_run(["pkg","audit",legacy],true,"\"ffi\"")
   ;; Installing: an undeclared package is allowed until strict is asked for.
   def str app=_package(d,"app","","")
   def list add=["pkg","add","--manifest",app+"/ny.pkg.json","--root"]
   _=_run(add+[app+"/mods","legacy_pkg",legacy])
   _=_run(add+[app+"/mods2","ffi_bad",ffi_bad],true,"\"ffi\"")
   _=_run(add+[app+"/mods3","legacy_pkg2",legacy],true,"\"ffi\"",["NYTRIX_PKG_STRICT_CAPS=1"])
   _=_run(add+[app+"/mods4","cb_ok",cb_ok],false,"",["NYTRIX_PKG_STRICT_CAPS=1"])
}

fn _section(str name,str work) any {
   _cache=work+"/cache-"+name
   def str d=work+"/"+name
   match name {
      "small" -> { _=_check(d,3,3) }
      "large" -> { _=_check(d,48,64) }
      "suite" -> { _=_suite(d) }
      "named" -> { _=_named(d) }
      "argv" -> { _=_argv(d) }
      "packages" -> { _=_packages(d) }
      _ -> { _=_fail("unknown section "+name) }
   }
   print(name+" passed")
}

mut list given=[]
for a in args() { given=given.append(to_str(a)) }
mut int first=0
while first<given.len && !str.endswith(given[first],"/ny") && !str.endswith(given[first],"/ny.exe") && given[first]!="ny" { first+=1 }

if first>=given.len { print("usage: feedback.ny NY_BINARY [SECTION...]") exit(2) }
_ny=str.startswith(given[first],"/") ? given[first] : getcwd()+"/"+given[first]
def list names=first+1<given.len ? slice(given,first+1,given.len) : ["small","large","suite","named","argv","packages"]
_work=str.strip(to_str(run_capture("mktemp",["-d"])["stdout"]))
for name in names { _=_section(name,_work) }
_=run_capture("rm",["-rf",_work],nil,false)
print("Feedback probes passed")
