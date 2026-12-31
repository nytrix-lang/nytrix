;; Linux process, cache and file boundary checks for the optional Ny workers.
;;
;;   ny etc/labs/tests/code/probes/tools/process_parity.ny [BIN-DIR]
use core
use core.str as str
use core.mem as mem
use core.math.parse.data.json as json
use core.os (getcwd,file_read,file_write,file_exists,list_dir,monotonic_ns,msleep,env,thread_spawn_call,thread_join,run_capture)
use core.os.args (positionals)
use core.os.path as ospath
use core.os.fs as fs
use core.os.io as io
use core.os.sys (sys_kill)
use core.os.net.socket (socket_bind, close_socket)
use core.comp.tools.project.files as files

extern "" {
   fn _c_unlink(ptr path) i32 as "unlink"
   fn _c_symlink(ptr target,ptr link) i32 as "symlink"
   fn _c_access(ptr path,i32 mode) i32 as "access"
   fn _c_socket(i32 domain,i32 typ,i32 protocol) i32 as "socket"
   fn _c_bind(i32 fd,ptr addr,i32 len) i32 as "bind"
   fn _c_listen(i32 fd,i32 backlog) i32 as "listen"
   fn _c_close(i32 fd) i32 as "close"
}

def list FIXTURES = ["etc/labs/tests/lang/values/local-list-int-arithmetic.nshape",
   "etc/labs/tests/lang/values/store64-raw-arithmetic.nshape"]
mut str BIN = ""

fn _fail(str why) any { files.fail(why,1) }

fn _abs(str path) str {
   ospath.is_abs(path) ? ospath.normalize(path) : ospath.normalize(getcwd()+"/"+path)
}

fn _put(str path,str data) {
   match file_write(path,data) {
      ok(_) -> {}
      err(_) -> _fail("cannot write "+path)
   }
}

fn _get(str path) str {
   match file_read(path) {
      ok(text) -> { text }
      err(_) -> { _fail("cannot read "+path) "" }
   }
}

fn _unlink(str path) { _= _c_unlink(mem.cstr(path)) }

fn _symlink(str target,str link) {
   if _c_symlink(mem.cstr(target),mem.cstr(link))!=0 { _fail("cannot symlink "+link) }
}

fn _envprefix(list vars,list argv) list {
   mut out=["/usr/bin/env"]
   for v in vars { out=out.append(to_str(v)) }
   for a in argv { out=out.append(to_str(a)) }
   out
}

fn _run(list argv,list envvars=[],int seconds=30) dict {
   files.run(_envprefix(envvars,argv),seconds)
}

fn _worker_raw(str mode,str data,int status=0) str {
   def dict r=run_capture([BIN+"/ny-tool-read",mode,to_str(data.len)],[],data,false)
   def int code=int(r.get("code",1))
   if code!=status {
      _fail("worker "+mode+" rc="+to_str(code)+" wanted "+to_str(status)+": "+to_str(r.get("stdout","")))
   }
   to_str(r.get("stdout",""))
}

fn _worker(str mode,str data) str { _worker_raw(mode,data,0) }

fn _json_quote(str s) str { json.json_encode(s) }

fn _argv_json(list words) str {
   mut list quoted=[]
   for w in words { quoted=quoted.append(_json_quote(to_str(w))) }
   "["+str.join(quoted,", ")+"]"
}

fn _benchmark(str root) {
   if !file_exists(BIN+"/ny-perf") { return }
   def str pattern="absent \"fixture\" with spaces"
   for mode in ["native","perf"] {
      def str out=root+"/pack "+to_str(mode)
      def dict r=_run([BIN+"/ny-perf","bench","--root",getcwd(),"--out",out,
            "--pattern",pattern,"--runs","1","--ny",BIN+"/ny-full","--nyc",BIN+"/nyc",
            "--ny-test","/bin/true","--asm-cache",root+"/asm cache"],
         ["NYTRIX_TOOL_ENGINE="+to_str(mode)],15)
      if int(r.get("code",1))!=0 { _fail("bench pack failed for "+to_str(mode)+": "+to_str(r.get("stdout",""))) }
      def str raw=_get(out+"/manifest.json")
      def any decoded=json.json_decode(raw)
      if !is_dict(decoded) { _fail("manifest is not JSON") }
      def dict manifest=decoded
      def dict settings=manifest.get("settings",{})
      if to_str(settings.get("pattern",""))!=pattern || bool(settings.get("concurrent_asm",true)) {
         _fail("bad manifest settings")
      }
      def list commands=manifest.get("commands",[])
      if commands.len!=1 { _fail("expected one manifest command") }
      def dict command=commands[0]
      def list argv=command.get("argv",[])
      if argv.len<2 || to_str(argv[argv.len-2])!="--pattern" || to_str(argv[argv.len-1])!=pattern {
         _fail("manifest argv lost pattern")
      }
      def dict host=manifest.get("host",{})
      def list fields=[
         _json_quote(to_str(manifest.get("generated_utc",""))),
         _json_quote(to_str(host.get("platform",""))),
         _json_quote(to_str(host.get("machine",""))),
         to_str(int(settings.get("runs",0))),
         to_str(int(settings.get("timeout",0))),
         _json_quote(to_str(settings.get("pattern",""))),
         to_str(int(settings.get("jobs",0))),
         to_str(int(settings.get("asm_jobs",0))),
         bool(settings.get("asm_all",false)) ? "true" : "false",
         _json_quote(to_str(settings.get("asm_cache",""))),
         _json_quote(to_str(command.get("route",""))),
         "\"\"",
         _argv_json(argv),
         to_str(int(command.get("exit_code",0))),
         str.to_fixed(float(command.get("seconds",0.0)),3),
         _json_quote(to_str(command.get("log",""))),
         "0",
         "\"\""
      ]
      def str data=str.join(fields,chr(0))+chr(0)
      def str produced=_worker("bench-pack-manifest",data)
      if produced!=raw { _fail("bench-pack manifest parity mismatch for "+to_str(mode)) }
   }
}

fn _trial_data(int kind,int status,str a,str b) str {
   chr(kind)+chr(status)+chr(a.len&255)+chr((a.len>>8)&255)+
   chr((a.len>>16)&255)+chr((a.len>>24)&255)+a+b
}

fn _trials() {
   for wanted in [16,2] {
      def str data=to_str(int(wanted))+chr(0)+"2"+chr(0)+"1"+chr(0)+"4"+chr(0)
      def list got=str.split(str.strip(_worker("fuzz-pool",data)),"\n")
      def list want=[to_str(int(wanted)>4 ? 4 : int(wanted)),"1","4","9","12"]
      if got.len!=want.len { _fail("fuzz-pool line count") }
      for i in range(want.len) {
         if to_str(got[i])!=to_str(want[i]) { _fail("fuzz-pool mismatch") }
      }
   }
   def list cases=[
      [0,0,"a"+chr(0)+"b","a"+chr(0)+"c",1],
      [0,0,"a"+chr(0)+"b","a"+chr(0)+"b",0],
      [0,1,"","",1],
      [1,1,"err","x error",1],
      [1,1,"err","x er",0],
      [1,0,"err","error",0],
      [1,124,"err","error",0],
      [1,127,"err","error",0]
   ]
   for row in cases {
      def list entry=row
      def str data=_trial_data(int(entry[0]),int(entry[1]),to_str(entry[2]),to_str(entry[3]))
      def str out=_worker("fuzz-trial",data)
      if out!=to_str(entry[4])+"\n" { _fail("fuzz-trial decision mismatch") }
   }
   _worker_raw("fuzz-trial",chr(0)+chr(0)+chr(255)+chr(255)+chr(255)+chr(255),2)
}

fn _parse_sections(str text) dict {
   mut dict ids={}
   for line in str.split(text,"\n") {
      def str row=to_str(line)
      def int lb=str.find(row,"[")
      if lb<0 { continue }
      mut int i=lb+1
      while i<row.len && load8(row,i)==32 { i+=1 }
      mut int value=0
      mut bool digits=false
      while i<row.len && load8(row,i)>=48 && load8(row,i)<=57 {
         value=value*10+load8(row,i)-48
         digits=true
         i+=1
      }
      if !digits { continue }
      while i<row.len && load8(row,i)==32 { i+=1 }
      if i>=row.len || load8(row,i)!=93 { continue }
      i+=1
      while i<row.len && load8(row,i)==32 { i+=1 }
      if i>=row.len || load8(row,i)!=46 { continue }
      def int start=i
      while i<row.len {
         def int c=load8(row,i)
         if c<=32 { break }
         i+=1
      }
      ids[str._substr(row,start,i)]=value+1
   }
   ids
}

fn _objects(str root) {
   def str obj=root+"/probe.o"
   mut list commands=[["cc"]]
   def dict uname=run_capture(["uname","-m"],[],nil,false)
   if str.strip(to_str(uname.get("stdout","")))=="x86_64" {
      commands=commands.append(["cc","-m32"])
   }
   def dict clang=run_capture(["clang","--version"],[],nil,false)
   if int(clang.get("code",1))==0 {
      commands=commands.append(["clang","--target=aarch64-linux-gnu"])
   }
   def str source="int v=2; int f(void){return v;}"
   for cc in commands {
      mut list cmd=[]
      for a in cc { cmd=cmd.append(to_str(a)) }
      for a in ["-c","-x","c","-o",obj,"-"] { cmd=cmd.append(a) }
      def dict cr=run_capture(cmd,[],source,false)
      if int(cr.get("code",1))!=0 { _fail("compile probe object failed: "+to_str(cr.get("stdout",""))) }
      def dict rr=run_capture(["readelf","-SW",obj],[],nil,false)
      if int(rr.get("code",1))!=0 { _fail("readelf failed") }
      def dict ids=_parse_sections(to_str(rr.get("stdout","")))
      def str data=_get(obj)
      def str reloc=load8(data,4)==2 ? ".rela.text" : ".rel.text"
      mut list expected=[]
      for name in [".text",".symtab",".strtab",reloc,".data"] {
         expected=expected.append(int(ids.get(name,0)))
      }
      mut list got=[]
      for line in str.split(str.strip(_worker("test-elf-sections",data)),"\n") {
         if to_str(line)!="" { got=got.append(str.atoi(to_str(line))) }
      }
      if got.len!=expected.len { _fail("ELF section count mismatch") }
      for i in range(expected.len) {
         if int(got[i])!=int(expected[i]) { _fail("ELF section index mismatch") }
      }
      _worker_raw("test-elf-sections",str._substr(data,0,52),2)
      _worker_raw("test-elf-sections",str._substr(data,0,5)+chr(2)+str._substr(data,6,data.len),2)
   }
}

fn _probe(str root,str pulse) int {
   def str data=root+chr(0)+pulse+chr(0)
   def dict r=run_capture([BIN+"/ny-tool-read","test-host",to_str(data.len)],[],data,false)
   if int(r.get("code",1))!=0 { _fail("test-host worker failed") }
   str.atoi(str.strip(to_str(r.get("stdout",""))))
}

fn _unix_bind(str path) list {
   def int fd=_c_socket(1,1,0)
   if fd<0 { def int reason=__errno() return [-1,reason] }
   def ptr addr=zalloc(110)
   if !addr { _c_close(fd) return [-1,0] }
   store16(addr,1,0)
   mut int i=0
   while i<path.len { store8(addr,load8(path,i),2+i) i+=1 }
   if _c_bind(fd,addr,110)<0 || _c_listen(fd,1)<0 {
      def int reason=__errno()
      _c_close(fd)
      free(addr)
      return [-1,reason]
   }
   free(addr)
   [fd,0]
}

fn _services(str root) {
   mut int loopback=0
   def int lfd=socket_bind("127.0.0.1",0)
   if lfd>=0 { loopback=1 _=close_socket(lfd) }
   if _probe(root,"1")!=(loopback|2) { _fail("host services pulse probe mismatch") }
   def int expected_audio=_c_access(mem.cstr("/dev/snd"),6)==0 ? (loopback|2) : loopback
   if _probe(root,"0")!=expected_audio { _fail("host services audio probe mismatch") }
   def list bound=_unix_bind(root+"/pipewire-0")
   def int fd=int(bound[0])
   def int reason=int(bound[1])
   if fd>=0 {
      if _probe(root,"0")!=(loopback|2) { _fail("host services unix listener probe mismatch") }
      _c_close(fd)
   } elif reason==13 || reason==1 {
      print("Local socket binding unavailable, skipping listener")
   } else {
      _fail("unexpected unix socket failure: "+to_str(reason))
   }
}

fn _publish(str root,str corpus,int i,str engine) int {
   def dict record={"case":"sample","expected_output":"1",
      "c_source":root+"/c_source","ny_source":root+"/ny_source",
      "nytrix_ir":root+"/nytrix_ir","structural_hash":to_str(i)}
   def str artifact=root+"/case-"+to_str(i)+".json"
   _put(artifact,json.json_encode(record))
   def dict r=_run([BIN+"/ny-test","fuzz","corpus","promote",artifact,"--corpus-dir",corpus],
      ["NYTRIX_TOOL_ENGINE="+engine],15)
   int(r.get("code",1))
}

fn _publish_thread(any root,any corpus,any i,any engine) any {
   _publish(to_str(root),to_str(corpus),int(i),to_str(engine))
}

fn _promotion(str root,str engine) {
   def str corpus=root+"/corpus"
   def str outside=root+"/outside"
   def str cases=corpus+"/cases"
   for key in ["c_source","ny_source","nytrix_ir"] { _put(root+"/"+to_str(key),to_str(key)) }
   if !is_ok(fs.make_dir(outside)) { _fail("cannot create outside") }
   if !is_ok(fs.make_dir(corpus)) { _fail("cannot create corpus") }
   _symlink(outside,cases)
   if _publish(root,corpus,0,engine)==0 { _fail("promotion wrote through symlink") }
   if list_dir(outside).len!=0 { _fail("promotion escaped corpus") }
   _unlink(cases)
   mut list handles=[]
   for i in range(4) {
      handles=handles.append(thread_spawn_call(_publish_thread,[root,corpus,i,engine]))
   }
   for h in handles {
      if int(thread_join(h))!=0 { _fail("concurrent promotion failed") }
   }
   def str manifest_before=_get(corpus+"/nytrix_corpus.json")
   def any before_doc=json.json_decode(manifest_before)
   if !is_dict(before_doc) { _fail("corpus manifest invalid") }
   def list entries=before_doc.get("entries",[])
   if entries.len!=4 || list_dir(cases).len!=4 { _fail("corpus entry count") }
   for item in entries {
      if !is_dict(item) { _fail("corpus entry is not an object") }
      def any entry=item
      def str id=to_str(entry.get("id",""))
      if _get(cases+"/"+id+"/case.c")!="c_source" ||
      _get(cases+"/"+id+"/case.ny")!="ny_source" ||
      _get(cases+"/"+id+"/case.nytrix.json")!="nytrix_ir" {
         _fail("corpus artifact content mismatch")
      }
   }
   if _publish(root,corpus,0,engine)!=0 { _fail("idempotent promotion failed") }
   if _get(corpus+"/nytrix_corpus.json")!=manifest_before { _fail("idempotent promotion rewrote manifest") }
   def str source=root+"/ny_source"
   _unlink(source)
   _symlink(root+"/c_source",source)
   if _publish(root,corpus,5,engine)==0 { _fail("promotion followed source symlink") }
   if _get(corpus+"/nytrix_corpus.json")!=manifest_before || list_dir(cases).len!=4 {
      _fail("failed promotion changed corpus")
   }
}

fn _drain(any proc) str { io.recv_all(proc,4096) }

fn _proc_state(str path) str {
   def Result<str,int> read=file_read(path)
   if !is_ok(read) { return "" }
   def str text=unwrap(read)
   def int close=str.find_last(text,")")
   if close<0 || close+2>=text.len { return "" }
   mut int at=close+2
   while at<text.len && load8(text,at)==32 { at+=1 }
   at<text.len ? str._substr(text,at,at+1) : ""
}

fn _live_ids(str live) list {
   mut list ids=[]
   if !file_exists(live) { return ids }
   mut str text=str.strip(_get(live))
   if text=="" { return ids }
   text=str.str_replace(text,"\n"," ")
   text=str.str_replace(text,"\t"," ")
   for word in str.split(text," ") {
      if to_str(word)!="" { ids=ids.append(to_str(word)) }
   }
   ids
}

fn _cancelled(str helper,str root,str engine,int signum) {
   def str live=root+"/children"
   def str fake=root+"/ny-full"
   _symlink(helper,fake)
   mut list argv=["/usr/bin/env","LIVE="+live,"NYTRIX_TOOL_ENGINE="+engine,
      BIN+"/ny-test","--bin",fake,"--jobs","2","--cold"]
   for fixture in FIXTURES { argv=argv.append(to_str(fixture)) }
   def any proc=io.spawn("/usr/bin/env",argv)
   if is_int(proc) { _fail("cannot spawn cancellation test") }
   _=io.shutdown_send(proc)
   def int child_pid=int(proc.get("pid",-1))
   if child_pid<=0 { _fail("invalid test process ID") }
   def any drain=thread_spawn_call(_drain,[proc])
   mut int start=monotonic_ns()
   while monotonic_ns()-start<5000000000 {
      if _live_ids(live).len>=4 { break }
      if _proc_state("/proc/"+to_str(child_pid)+"/stat")=="" { break }
      msleep(20)
   }
   _=sys_kill(child_pid,signum)
   mut bool exited=false
   start=monotonic_ns()
   while monotonic_ns()-start<3000000000 {
      def str state=_proc_state("/proc/"+to_str(child_pid)+"/stat")
      if state=="" || state=="Z" { exited=true break }
      msleep(10)
   }
   if !exited { _=sys_kill(child_pid,9) }
   def list ids=_live_ids(live)
   mut bool descendants_clear=false
   start=monotonic_ns()
   while monotonic_ns()-start<1000000000 {
      mut bool active=false
      for id in ids {
         def str state=_proc_state("/proc/"+to_str(id)+"/stat")
         if state!="" && state!="Z" { active=true }
      }
      if !active { descendants_clear=true break }
      msleep(10)
   }
   if !descendants_clear {
      for id in ids {
         def int child=str.atoi(to_str(id))
         def str state=_proc_state("/proc/"+to_str(id)+"/stat")
         if child>1 && state!="" && state!="Z" { _=sys_kill(child,9) }
      }
   }
   ;; Descendants inherit the pipe. Drain it before closing and reaping once.
   def str output=to_str(thread_join(drain))
   def Result<int,any> status=io.close(proc)
   if !descendants_clear { _fail("live descendants after cancellation") }
   def int code=is_ok(status) ? int(unwrap(status)) : -1
   if code!=128+signum || ids.len<4 {
      _fail("cancellation exit="+to_str(code)+" ids="+to_str(ids.len)+" out="+output)
   }
}

fn _boundaries(str helper,str root,str engine) {
   def str sentinel=root+"/outside"
   _put(sentinel,"unchanged")
   _symlink(helper,root+"/yarpgen")
   _symlink(helper,root+"/ref")
   def str oldpath=to_str(env("PATH"))
   for kind in ["link","size","output"] {
      def str out=root+"/"+to_str(kind)
      def dict r=_run([BIN+"/ny-fuzz","run","--gen","yarpgen","--ref",root+"/ref",
            "--file-mib","1","--jobs","2","--seeds","1:3","--out",out,"--keep"],
         ["NYTRIX_TOOL_ENGINE="+engine,"CASE="+to_str(kind),
            "PATH="+root+":"+oldpath,"OUTSIDE="+sentinel],15)
      if int(r.get("code",1))!=0 || !str.str_contains(to_str(r.get("stdout","")),"2 invalid") {
         _fail("boundary run failed for "+to_str(kind)+": "+to_str(r.get("stdout","")))
      }
      if _get(sentinel)!="unchanged" || file_exists(root+"/outside.called") {
         _fail("fuzz boundary escaped for "+to_str(kind))
      }
      ;; A generator failure can also count as invalid. Inspect both seeds.
      mut int count=0
      for entry in list_dir(out) {
         def str dir=out+"/"+to_str(entry)
         if !file_exists(dir+"/driver.c") { continue }
         count+=1
         if to_str(kind)=="size" {
            if files.size(dir+"/func.c")!=1048576 { _fail("bounded output size mismatch") }
         } elif !files.is_link(dir+(to_str(kind)=="link" ? "/func.c" : "/ref")) {
            _fail("missing boundary symlink for "+to_str(kind))
         }
      }
      if count!=2 { _fail("boundary fixture count mismatch for "+to_str(kind)) }
   }
}

fn _folder(str path) str {
   if !is_ok(fs.make_dir(path)) { _fail("cannot create "+path) }
   path
}

fn _main() {
   def list words=positionals()
   BIN=_abs(words.len>0 ? to_str(words[0]) : "build/release")
   def str root=files.scratch("/tmp")
   _benchmark(root)
   _trials()
   _objects(root)
   _services(root)
   def str helper=root+"/child"
   def dict build=files.run([BIN+"/ny-full","-O2","-o",helper,
         "etc/labs/tests/code/probes/tools/parity_child.ny"],60)
   if !bool(build["ok"]) { _fail("cannot build child fixture: "+to_str(build["stdout"])) }
   for selector in ["native","test"] {
      def str engine=to_str(selector)
      _promotion(_folder(root+"/promotion-"+engine),engine)
      for signum in [2,15] {
         _cancelled(helper,_folder(root+"/cancel-"+engine+"-"+to_str(signum)),engine,int(signum))
      }
   }
   if file_exists(BIN+"/ny-fuzz") {
      for selector in ["native","fuzz"] {
         def str engine=to_str(selector)
         _boundaries(helper,_folder(root+"/bounds-"+engine),engine)
      }
   }
   files.tidy()
   print("Process parity passed")
}

#main { _main() }
