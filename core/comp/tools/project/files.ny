;; What the project tools share: paths that stay inside a project, scratch
;; folders that are always cleaned up, and publishing without overwriting.
module core.comp.tools.project.files(fail,arguments,option,flag,is_link,safe,project_path,plain_name,make_dirs,scratch,tidy,publish,text,digest,run,taken,start,done,finish,odd,size,runnable)
use core
use core.str as str
use core.os (args,exit,file_read,file_exists,file_remove,file_rename,ticks,now_ms,msleep,thread_spawn_call,thread_join,IS_WINDOWS)
use core.os.io as io
use core.os.sys (sys_kill)
use core.os.fs as fs
use core.math.hash (sha256_hex)

#windows {} #else {
   extern "" {
      fn _hard_link(str from,str to) i32 as "link"
      fn _read_link(str path,ptr out,u64 room) i64 as "readlink"
   }
} #endif
#windows {
   extern "" { fn _can(str path,i32 mode) i32 as "_access" }
} #else {
   extern "" { fn _can(str path,i32 mode) i32 as "access" }
} #endif
extern "" {
   fn _file_open(str path,str mode) ptr as "fopen"
   fn _file_seek(ptr f,i64 at,i32 from) i32 as "fseek"
   fn _file_tell(ptr f) i64 as "ftell"
   fn _file_close(ptr f) i32 as "fclose"
}

mut str _scratch=""

fn taken(str path) bool { file_exists(path) || is_link(path) }

fn is_link(str path) bool {
   #windows { return false } #else {
      def ptr out=malloc(16)
      ;; Only the sign is used: nothing but a link can be read as one.
      def bool found=int(_read_link(path,out,16))>=0
      free(out)
      return found
   } #endif
}

fn _remove(str path) {
   ;; Links are removed, never followed.
   if !is_link(path) && fs.is_dir(path) {
      for name in fs.list_dir(path) { _remove(path+"/"+to_str(name)) }
      _=fs.remove_dir(path)
   } else { _=file_remove(path) }
}

fn scratch(str parent) str {
   "A new folder below `parent`, removed by `tidy` or by `fail`."
   for i in range(64) {
      def str path=parent+"/.ny-stage-"+to_str(ticks())+"-"+to_str(i)
      if is_ok(fs.make_dir(path)) { _scratch=path return path }
   }
   fail("cannot create a working folder in "+parent)
   ""
}

fn tidy() {
   if _scratch!="" { def str old=_scratch _scratch="" _remove(old) }
}

fn fail(str why,int code=2) {
   tidy()
   print("error: "+why)
   exit(code)
}

fn arguments() list {
   ;; What follows the script itself.
   def list all=args()
   mut list left=[]
   mut int from=all.len>0 && str.endswith(to_str(all[0]),".ny") ? 1 : 0
   if from==0 && all.len>1 && str.endswith(to_str(all[1]),".ny") && !str.startswith(to_str(all[0]),"-") { from=2 }
   for i in range(from,all.len) { left=left.append(to_str(all[i])) }
   left
}

fn option(list words,str name) list {
   "Every value given as `--name VALUE` or `--name=VALUE`, up to a lone `--`."
   mut list found=[]
   mut int i=0
   while i<words.len && to_str(words[i])!="--" {
      def str w=to_str(words[i])
      if w==name {
         if i+1>=words.len { fail(name+" needs a value") }
         found=found.append(to_str(words[i+1])) i+=1
      } elif str.startswith(w,name+"=") { found=found.append(str._substr(w,name.len+1,w.len)) }
      i+=1
   }
   found
}

fn flag(list words,str name) bool {
   for w in words { if to_str(w)=="--" { return false } if to_str(w)==name { return true } }
   false
}

fn safe(str root,str name) str {
   "Why `name` is not a plain path inside `root`; empty when it is one."
   if name=="" || str.startswith(name,"/") { return "expected a project-relative path: "+name }
   for i in range(name.len) {
      def int c=load8(name,i)
      if c<32 || c==92 || c==58 { return "invalid path: "+name }
   }
   mut str at=root
   mut int parts=0
   for part in str.split(name,"/") {
      def str p=to_str(part)
      if p=="" || p=="." { continue }
      if p==".." { return "expected a project-relative path: "+name }
      at=at+"/"+p parts+=1
      if is_link(at) { return "symlink in path: "+at }
   }
   parts==0 ? "expected a project-relative path: "+name : ""
}

fn project_path(str root,str name) str {
   def str why=safe(root,name)
   if why!="" { fail(why) }
   mut list parts=[]
   for part in str.split(name,"/") { if to_str(part)!="" && to_str(part)!="." { parts=parts.append(to_str(part)) } }
   root+"/"+str.join(parts,"/")
}

fn plain_name(str name) bool {
   ;; Letters, digits, hyphens and underscores, with at least one of the first two.
   mut bool real=false
   for i in range(name.len) {
      def int c=load8(name,i)
      if (c>=48 && c<=57) || (c>=65 && c<=90) || (c>=97 && c<=122) { real=true }
      elif c!=45 && c!=95 { return false }
   }
   real
}

fn make_dirs(str path) {
   mut str at=""
   for part in str.split(path,"/") {
      if to_str(part)=="" { continue }
      at=at==""  && !str.startswith(path,"/") ? to_str(part) : at+"/"+to_str(part)
      if !fs.is_dir(at) { _=fs.make_dir(at) }
   }
   if !fs.is_dir(path) { fail("cannot create "+path) }
}

fn publish(str made,str target) bool {
   "Give a finished file its name in one step. False when the name is taken."
   #windows {
      if taken(target) { return false }
      return is_ok(file_rename(made,target))
   } #else { return int(_hard_link(made,target))==0 } #endif
}

fn text(str path) str {
   def r=file_read(path)
   if !is_ok(r) { fail("cannot read "+path) }
   unwrap(r)
}

fn digest(str path) str {
   "SHA-256 of a file; empty when it cannot be read."
   if !fs.is_file(path) { return "" }
   def r=file_read(path)
   is_ok(r) ? sha256_hex(unwrap(r)) : ""
}

;; Commands run beside this one. `start` returns at once, `done` never waits.
fn _drain(dict proc,ptr mark) str {
   def str said=io.recv_all(proc,65536)
   store8(mark,1,0)
   said
}

fn start(list words,int seconds) dict {
   def any proc=io.spawn(to_str(words[0]),words)
   if is_int(proc) { return {"failed":true} }
   _=io.shutdown_send(proc)
   def ptr mark=zalloc(8)
   {"failed":false,"proc":proc,"mark":mark,"thread":thread_spawn_call(_drain,[proc,mark]),"until":now_ms()+seconds*1000,"late":false}
}

fn done(dict job) bool {
   if bool(job["failed"]) || load8(job["mark"],0)!=0 { return true }
   if !bool(job["late"]) && now_ms()>int(job["until"]) {
      job["late"]=true
      _=sys_kill(int(job["proc"]["pid"]),9)
   }
   false
}

fn finish(dict job) dict {
   "Wait for a started command: its exit code and everything it printed."
   if bool(job["failed"]) { return {"code":127,"ok":false,"stdout":"cannot start the command"} }
   while !done(job) { msleep(3) }
   mut str said=to_str(thread_join(job["thread"]))
   def status=io.close(job["proc"])
   free(job["mark"])
   mut int code=is_ok(status) ? int(unwrap(status)) : 1
   if bool(job["late"]) { code=124 said=said+"\ntimed out" }
   {"code":code,"ok":code==0,"stdout":said}
}

fn run(list words,int seconds) dict { finish(start(words,seconds)) }

fn odd(str path) str {
   "The first link, device or pipe at or below `path`; empty when there is none."
   #windows { return "" } #else {
      def dict r=run(["find",path,"!","-type","f","!","-type","d"],60)
      return bool(r["ok"]) ? to_str(str.split(to_str(r["stdout"]),"\n")[0]) : path
   } #endif
}

fn size(str path) int {
   def ptr f=_file_open(path,"rb")
   if !f { return -1 }
   _=_file_seek(f,0,2)
   def int n=_file_tell(f)
   _=_file_close(f)
   n
}

fn runnable(str path) bool { fs.is_file(path) && size(path)>0 && int(_can(path,IS_WINDOWS ? 0 : 1))==0 }
