;; Alternating compile latency and per-child RSS comparison.
;; Run: ny this-file.ny build/release/ny-full build/native-z3off-current/ny-full
;; Measures equivalent compilation, not solver-theory parity or SMT throughput.
use core
use core.os (file_read, monotonic_ns)
use core.os.io as proc_io
use core.os.process (waitpid)
use core.os.sys (sys_close_quiet)
use core.os.args (positionals)
use core.math.stat (median)
use core.str (find, split, startswith, strip)

extern "" { fn sleep_us(i32 microseconds) i32 as "usleep" }
def CASES=[
   ["arithmetic",["-O2","-std","none","--run=none","-c"],
      "fn accumulate(int n) int { mut total=0 mut i=0 while i<n { total+=i*i+3 i+=1 } total }\n#main { print(accumulate(20)) }"],
   ["proof-auto",["-O2","--run=none","--type-solver=auto","-c"],
      "use core\nassert_compile(5 < 6, \"bound\")\nassert_compile(5 >= 5, \"equal\")\n"]
]

fn compile_once(str binary, list flags, str source, list rss_out) float {
   mut argv=[binary]
   mut i=0
   while i<flags.len { argv=argv.append(to_str(flags[i])) i+=1 }
   argv=argv.append(source)
   def start=monotonic_ns()
   def process=proc_io.spawn(binary,argv)
   assert(is_dict(process),"failed to start compiler: "+binary)
   def pid=int(process.get("pid",0))
   assert(pid>0,"compiler child pid")
   def status_path="/proc/"+to_str(pid)+"/status"
   mut peak_rss=0
   mut exit_seen=false
   mut diagnostic=""
   while !exit_seen {
      match file_read(status_path) {
         ok(contents) -> {
            def lines=split(contents,"\n")
            mut li=0
            while li<lines.len {
               def line=to_str(lines[li])
               if startswith(line,"VmHWM:") {
                  def fields=split(strip(slice(line,6,line.len,1))," ")
                  if fields.len>0 {
                     def rss=int(atoi(to_str(fields[0])))
                     if rss>peak_rss { peak_rss=rss }
                  }
               } elif startswith(line,"State:") && find(line,"Z")>=0 { exit_seen=true }
               li+=1
            }
         }
         err(_) -> { exit_seen=true }
      }
      if !exit_seen { _=sleep_us(100) }
   }
   _=proc_io.shutdown_send(process)
   diagnostic=proc_io.recv_all(process,4096)
   _=sys_close_quiet(int(process.get("out",-1)))
   process["out"]=-1
   def exit_code=waitpid(pid,0)
   process["pid"]=0
   def elapsed=monotonic_ns()-start
   if exit_code!=0 { panic(binary+" compilation failed: "+to_str(diagnostic)) }
   assert(peak_rss>0,"could not sample child VmHWM from procfs")
   rss_out[0]=peak_rss
   float(elapsed)/1000000000.0
}

fn shuffled_order() list {
   mut order=["linked","no-z3","linked","no-z3","linked","no-z3","linked","no-z3","linked","no-z3"]
   mut state=21028
   mut i=order.len-1
   while i>0 {
      state=(state*1664525+1013904223)&0xffffffff
      def j=state%(i+1)
      def old=order[i]
      order[i]=order[j]
      order[j]=old
      i-=1
   }
   order
}

#main {
   def args=positionals()
   assert(args.len==2,"usage: native-z3off-performance.ny /path/to/linked-ny-full /path/to/no-z3-ny-full")
   def linked=to_str(args[0])
   def no_z3=to_str(args[1])
   mut ci=0
   while ci<CASES.len {
      def row=CASES[ci]
      def name=to_str(row[0])
      def flags=row[1]
      def source=to_str(row[2])
      mut warm_rss=[0]
      _=compile_once(linked,flags,source,warm_rss)
      _=compile_once(no_z3,flags,source,warm_rss)
      mut linked_samples=[]
      mut no_z3_samples=[]
      mut linked_rss=[]
      mut no_z3_rss=[]
      def order=shuffled_order()
      mut oi=0
      while oi<order.len {
         if to_str(order[oi])=="linked" {
            mut rss=[0]
            linked_samples=linked_samples.append(compile_once(linked,flags,source,rss))
            linked_rss=linked_rss.append(int(rss[0]))
         } else {
            mut rss=[0]
            no_z3_samples=no_z3_samples.append(compile_once(no_z3,flags,source,rss))
            no_z3_rss=no_z3_rss.append(int(rss[0]))
         }
         oi+=1
      }
      def linked_time=median(linked_samples)
      def no_z3_time=median(no_z3_samples)
      def linked_peak_rss=median(linked_rss)
      def no_z3_peak_rss=median(no_z3_rss)
      print("CASE ",name," 5 warmed samples per binary")
      print("  linked: median_wall_s=",linked_time," median_peak_rss_kb=",linked_peak_rss," samples_s=",linked_samples)
      print("  no-z3: median_wall_s=",no_z3_time," median_peak_rss_kb=",no_z3_peak_rss," samples_s=",no_z3_samples)
      print("  no-z3/linked median compile latency ratio=",no_z3_time/linked_time,"x")
      ci+=1
   }
}
