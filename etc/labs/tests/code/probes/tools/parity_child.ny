;; Linux child processes for exec_parity and process_parity. Each probe
;; builds this once in its scratch directory and selects a role by argv[0].
use core
use core.str as str
use core.mem as mem
use core.os (args,env,exit,file_append,file_write,pid,waitpid)
use core.os.path as path
use core.os.sys (sys_write,sys_kill)

extern "" {
   fn _fork() i32 as "fork"
   fn _sleep(i32 seconds) i32 as "sleep"
   fn _exit(i32 code) as "_exit"
   fn _symlink(ptr target,ptr link) i32 as "symlink"
}

fn _perf(list words) {
   mut str trace=""
   for i in range(1,words.len) { trace=trace+"<"+to_str(words[i])+">\n" }
   if !is_ok(file_append(env("TRACE"),trace)) { exit(1) }
   ;; The order of these two streams in the combined report matters.
   _=sys_write(1,mem.cstr("stdout\n"),7)
   _=sys_write(2,mem.cstr("stderr\n"),7)
   if words.len>1 && to_str(words[1])=="report" { exit(str.atoi(env("FAIL"))) }
}

fn _compiler() {
   ;; Stay in the worker's process group so cancellation must reach both
   ;; generations. Only the parent touches managed values after the fork.
   def int child=_fork()
   if child<0 { exit(1) }
   if child==0 { _sleep(15) _exit(0) }
   if !is_ok(file_append(env("LIVE"),to_str(pid())+" "+to_str(child)+"\n")) {
      _=sys_kill(child,9)
   }
   _=waitpid(child,0)
}

fn _generate(list words) {
   def str prefix="--out-dir="
   if words.len<4 || !str.startswith(to_str(words[3]),prefix) { exit(2) }
   def str arg=to_str(words[3])
   def str dir=str._substr(arg,prefix.len,arg.len)
   if dir=="" || !is_ok(file_write(dir+"/driver.c","int main(void){return 0;}\n")) { exit(1) }
   def str source=dir+"/func.c"
   def str kind=env("CASE")
   if kind=="size" {
      if !is_ok(file_write(source,str.repeat(chr(0),2097152))) { exit(1) }
      return
   }
   if kind=="output" {
      if !is_ok(file_write(source,"int n;\n")) { exit(1) }
   } elif kind!="link" { exit(2) }
   if _symlink(mem.cstr(env("OUTSIDE")),mem.cstr(kind=="link" ? source : dir+"/ref"))!=0 { exit(1) }
}

#main {
   def list words=args()
   def str role=path.basename(to_str(words[0]))
   if role=="perf" { _perf(words) }
   elif role=="ny-signal" { _=sys_kill(pid(),15) exit(1) }
   elif role=="ny-full" { _compiler() }
   elif role=="yarpgen" { _generate(words) }
   elif role=="ref" { _=file_write(to_str(env("OUTSIDE"))+".called","") exit(1) }
}
