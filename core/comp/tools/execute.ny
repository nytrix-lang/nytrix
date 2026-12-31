;; AOT child entry point. Replace this process so the parent keeps the
;; same PID, process group, file descriptors, limits and wait status.
module core.comp.tools.execute(launch)
use core
use core.mem
use core.str (atoi)
use core.os (exit)
use core.os.args (argc, argv)

extern "" {
   fn execv(ptr path,ptr args) i32
   fn execvp(ptr path,ptr args) i32
   fn clock_gettime(i32 id,ptr time) i32
   fn write(i32 fd,ptr data,i64 size) i64
   fn close(i32 fd) i32
   fn perror(ptr label)
}

fn _profile(str op,int n) list {
   mut args = []
   mut start = n
   if op == "record" && n >= 4 {
      args = ["perf","record","-F",argv(4),"--user-callchains","-g","-o",argv(5)]
      start = 3
   } elif op == "stat" && n >= 2 {
      args = ["perf","stat","-r","3"]
      start = 1
   } elif op == "report" && n == 2 {
      return ["perf","report","-n","--stdio","-i",argv(4),"--max-stack","30"]
   } elif op == "graph" && n == 2 {
      return ["perf","report","-n","--stdio","-i",argv(4),"--children",
         "--hierarchy","--sort","overhead,dso,symbol","--max-stack","30"]
   }
   for i in range(start,n) { args = args.append(argv(i+3)) }
   args
}

fn launch() int {
   def mode = argv(1)
   def timed = mode == "timed-exact" || mode == "timed-path"
   def start = timed ? 4 : 3
   mut count = argc()-start
   if count < 1 || count > 4096 || argv(2).len == 0 { return 127 }
   mut profile = []
   if mode == "profile" {
      profile = _profile(argv(3),count)
      count = profile.len
      if count < 1 || count > 4096 { return 127 }
   } elif !timed && mode != "path" && mode != "exact" && mode != "fuzz" { return 127 }
   def ptr table = zalloc((count+1)*8)
   if !table { return 127 }
   mut keep = []
   mut total = 0
   for i in range(count) {
      mut str arg = ""
      if mode == "profile" { arg = to_str(profile[i]) } else { arg = argv(i+start) }
      total += arg.len+1
      if total > 2097152 { return 127 }
      def ptr copy = zalloc(arg.len+1)
      if !copy { return 127 }
      memcpy(copy,arg,arg.len)
      keep = keep.append(copy)
      store64_h(table,copy,i*8)
   }
   def path = cstr(argv(2))
   if timed {
      def fd=atoi(argv(3))
      if fd<3 { return 127 }
      def ptr stamp=zalloc(16)
      if stamp && clock_gettime(1,stamp)==0 { _=write(fd,stamp,16) }
      _=close(fd)
      if stamp { free(stamp) }
   }
   if mode == "exact" || mode == "timed-exact" { execv(path,table) }
   else { execvp(path,table) }
   if mode == "fuzz" { perror(path) }
   for copy in keep { free(copy) }
   free(table)
   127
}

#main { exit(launch()) }
