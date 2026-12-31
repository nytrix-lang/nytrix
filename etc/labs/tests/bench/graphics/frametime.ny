;; What one frame of a running engine really costs, from counters the driver
;; and the kernel keep for that process alone, so other programs on the
;; machine and the pace of the display do not count.
;; `ny frametime.ny NAME LOG [SECONDS]`: NAME is the program's file name, LOG
;; its output with NY_BENCH=1, which holds one line a frame.
use core
use core.str as str
use core.os (args, exit, file_read, list_dir, msleep)

fn text(str path) str { def t=file_read(path) is_ok(t) ? to_str(unwrap(t)) : "" }

fn find(str name) str {
   for d in list_dir("/proc") {
      def str id=to_str(d)
      if id.len==0 || load8(id,0)<48 || load8(id,0)>57 { continue }
      if str.strip(text("/proc/"+id+"/comm"))==name { return id }
   }
   ""
}

fn field(str t,str key) f64 {
   for line in str.split(t,"\n") {
      if str.startswith(line,key) { return float(str.atoi(str.strip(str.split(str.strip(str.split(line,":")[1])," ")[0]))) }
   }
   0.0
}

fn graphics(str id) f64 {
   ;; Milliseconds of graphics time so far. Several files describe one client.
   def dict clients={}
   for f in list_dir("/proc/"+id+"/fdinfo") {
      def str t=text("/proc/"+id+"/fdinfo/"+to_str(f))
      if !str.str_contains(t,"drm-engine-gfx") { continue }
      clients[to_str(field(t,"drm-client-id"))]=field(t,"drm-engine-gfx")+field(t,"drm-engine-compute")
   }
   mut f64 sum=0.0
   for k in clients.keys() { sum+=float(clients[k]) }
   sum/1000000.0
}

fn busy(str id) f64 {
   ;; Milliseconds the main thread has run.
   def list part=str.split(text("/proc/"+id+"/task/"+id+"/stat"),")")
   if part.len<2 { return 0.0 }
   def list f=str.split(str.strip(to_str(part[part.len-1]))," ")
   10.0*float(str.atoi(f[11])+str.atoi(f[12]))
}

fn frames(str log) f64 { float(str.split(text(log),"[studio:frame]").len-1) }
def list given=args()

if given.len<3 { print("frametime.ny NAME LOG [SECONDS]") exit(2) }
def int first=str.endswith(to_str(given[0]),".ny") || given.len>3 ? 1 : 0
def str name=to_str(given[first]),log=to_str(given[first+1])
def int seconds=given.len>first+2 ? str.atoi(to_str(given[first+2])) : 6
def str id=find(name)

if id=="" { print("not running: "+name) exit(1) }
def f64 g0=graphics(id),c0=busy(id),f0=frames(log)
msleep(seconds*1000)
def f64 n=frames(log)-f0

if n<1.0 { print("no frames in "+log) exit(1) }
print(name+" frames "+to_str(int(n))+" graphics ms "+to_str((graphics(id)-g0)/n)+" main thread ms "+to_str((busy(id)-c0)/n))
