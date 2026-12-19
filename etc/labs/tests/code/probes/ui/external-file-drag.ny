;; Native orchestration for the independent GTK external-file drag regression.
;; Run from the repository with:
;;   ny --native-only -O0 etc/labs/tests/code/probes/ui/external-file-drag.ny -- --backend x11
;; All input is sent only to a newly created private display. The harness
;; owns and reaps its own children, even when a negotiation check fails.
use core
use core.os as os
use core.os.args as cli
use core.os.fs as fs
use core.os.path as path
use core.os.process as process
use core.os.sys as sys
use core.os.time as clock
use core.os.subprocess (run_capture)
use core.math.parse.data.json (json_decode,json_encode,json_try_decode)
use core.str as str
use core.encoding as encoding

#link "libX11.so.6"
#link "libXtst.so.6"

extern "c" {
   fn child_wait(i32 pid,ptr status,i32 options) i32 as "waitpid"
   fn child_signal(i32 pid,i32 sig) i32 as "kill"
}
extern "X11" {
   fn XOpenDisplay(ptr name) ptr
   fn XCloseDisplay(ptr display) i32
   fn XDefaultRootWindow(ptr display) u64
   fn XFlush(ptr display) i32
   fn XMoveWindow(ptr display,u64 win,i32 x,i32 y) i32
   fn XRaiseWindow(ptr display,u64 win) i32
   fn XSetInputFocus(ptr display,u64 win,i32 revert,u64 time) i32
   fn XQueryPointer(ptr display,u64 win,ptr root,ptr child,ptr rx,ptr ry,ptr wx,ptr wy,ptr mask) i32
   fn XInternAtom(ptr display,ptr name,i32 only_existing) u64
   fn XGetSelectionOwner(ptr display,u64 atom) u64
   fn XCreateSimpleWindow(ptr display,u64 parent,i32 x,i32 y,u32 w,u32 h,u32 border,u64 edge,u64 bg) u64
}
extern "Xtst" {
   fn XTestFakeMotionEvent(ptr display,i32 screen,i32 x,i32 y,u64 delay) i32
   fn XTestFakeButtonEvent(ptr display,u32 button,i32 press,u64 delay) i32
}

def str SOURCE_TITLE="Ny external drag source"
def str RECEIVER_TITLE="Independent GTK File Receiver"
def str CONTENTS="actual drag fixture bytes\n"
def str BASE="etc/labs/tests/code/probes/ui/"
def list REMOVE_ENV=["DISPLAY","XAUTHORITY","WAYLAND_DISPLAY","WAYLAND_SOCKET","SWAYSOCK","I3SOCK",
   "DBUS_SESSION_BUS_ADDRESS","NYTRIX_UI_REPLAY","NY_UI_HEADLESS","NY_UI_HEADLESS_GUI","NY_GTOP_FRAMES",
   "NY_GTOP_SNAPSHOT","NY_DND_TRACE_DISPLAY","WAYLAND_DEBUG"]

fn usage() {
   print("external-file-drag --backend x11|wayland [--mode copy|metadata|move-only] [--ny PATH] [--opt -O0|-O2] [--output DIR]")
   print("  [--manager PATH | --source-bin PATH] [--manager-layout standalone|sidebar] [--row X Y]")
   print("  [--app-like-poll] [--x11-trace] [--wayland-trace] [--timeout SECONDS] [--unmapped-cover]")
   print("  [--stationary] [--preselect] [--repeat COUNT] [--rapid]")
}

@effects(all)
fn parse_options() dict {
   def list argv=cli.positionals()
   def dict a={"backend":"","mode":"copy","ny":"build/release/ny-full","opt":"-O0",
      "output":"build/manager-power/finish-external-drag","manager":"","source-bin":"",
      "manager-layout":"standalone","timeout":"15","repeat":"1","row":[],
      "app-like-poll":false,"x11-trace":false,"wayland-trace":false,"unmapped-cover":false,
      "stationary":false,"preselect":false,"rapid":false}
   mut int i=0
   while i<argv.len {
      def str token=argv[i]
      if token=="--help" || token=="-h" { usage() os.exit(0) }
      if !str.startswith(token,"--") { return {} }
      def int eq=str.find(token,"=")
      def str key=str.str_slice(token,2,eq>=0 ? eq : token.len)
      if !a.contains(key) { return {} }
      if is_bool(a[key]) {
         if eq>=0 { return {} }
         a[key]=true
      } elif key=="row" {
         if eq>=0 || i+2>=argv.len { return {} }
         a[key]=[str.atoi(argv[i+1]),str.atoi(argv[i+2])]
         i+=2
      } else {
         if eq>=0 { a[key]=str.str_slice(token,eq+1,token.len) }
         else {
            i+=1
            if i>=argv.len { return {} }
            a[key]=argv[i]
         }
      }
      i+=1
   }
   if !["x11","wayland"].contains(a["backend"]) || !["copy","metadata","move-only"].contains(a["mode"]) ||
      !["-O0","-O2"].contains(a["opt"]) || !["standalone","sidebar"].contains(a["manager-layout"]) { return {} }
   if (a["x11-trace"] && a["backend"]!="x11") || (a["wayland-trace"] && a["backend"]!="wayland") { return {} }
   if a["manager"]!="" && a["source-bin"]!="" { return {} }
   def int repeat=str.atoi(a["repeat"])
   def f64 timeout=str.atof(a["timeout"])
   def bool actual=a["manager"]!="" && a["backend"]=="wayland"
   if repeat<1 || (repeat>1 && !actual) || (a["rapid"] && !actual) || !(timeout>0.0) { return {} }
   a["repeat"]=repeat
   a["timeout"]=int(timeout*1000.0)
   if a["row"].len==0 { a["row"]=a["manager-layout"]=="standalone" ? [220,89] : [85,110] }
   a
}

fn fail(dict s,str why) bool {
   if s.get("error","")=="" { s["error"]=why }
   eprint(why)
   false
}

fn absolute(str p) str { path.normalize(path.is_abs(p) ? p : path.join(os.getcwd(),p)) }

fn repo_root() str {
   mut str d=os.getcwd()
   for i in range(12) {
      if fs.is_file(path.join(d,BASE+"external-file-drag-source.ny")) { return d }
      def str next=path.dirname(d)
      if next==d || next=="" { break }
      d=next
   }
   ""
}

fn read_text(str p) str {
   def r=os.file_read(p)
   is_ok(r) ? unwrap(r) : ""
}

fn write_text(dict s,str p,str v) bool {
   is_ok(os.file_write(p,v)) || fail(s,"Cannot write "+p)
}

fn work_file(dict s,str name) str { path.join(s["work"],name) }
fn receiver_file(dict s,str name) str { work_file(s,"receiver/"+name) }

;; Use argv, never interpolate paths or user arguments into a shell script.
;; env -u excludes inherited host connections from EVERY child.
fn private_argv(dict s,list command,str cwd="",dict extra={}) list {
   mut list a=["/usr/bin/env"]
   for key in REMOVE_ENV { a=a.append("-u").append(key) }
   a=a.append("-C").append(cwd=="" ? s["repo"] : cwd)
   def dict vars=clone(s["env"])
   for key in extra.keys() { vars[key]=extra[key] }
   for key in vars.keys() { a=a.append(to_str(key)+"="+to_str(vars[key])) }
   for arg in command { a=a.append(arg) }
   a
}

fn command(dict s,list argv,int seconds=10) str {
   mut list bounded=["timeout","--kill-after=3s",to_str(seconds)+"s"]
   for item in private_argv(s,argv) { bounded=bounded.append(item) }
   def result=run_capture(bounded,[],nil,false)
   if !result.get("ok",false) {
      _=fail(s,"Command failed ("+to_str(result.get("code"))+"): "+to_str(argv)+"\n"+to_str(result.get("stdout","")))
      return ""
   }
   to_str(result.get("stdout",""))
}

fn spawn(dict s,list argv,str name,str cwd="",dict extra={},str separate_stdout="") dict {
   def str log=work_file(s,name+".log")
   ;; exec replaces the redirection shell: the pid is the actual executable.
   mut list a=["/bin/sh","-c","log=$1; shift; exec \"$@\" >\"$log\" 2>&1","ny-drag",log]
   if separate_stdout!="" {
      a=["/bin/sh","-c","log=$1; out=$2; shift 2; exec \"$@\" >\"$out\" 2>\"$log\"","ny-drag",log,separate_stdout]
   }
   for arg in private_argv(s,argv,cwd,extra) { a=a.append(arg) }
   def p=process.popen("/bin/sh",a)
   if !is_list(p) || p.len<3 || int(p[0])<=0 {
      _=fail(s,"Cannot spawn "+name)
      return {}
   }
   sys.sys_close_quiet(int(p[1]))
   sys.sys_close_quiet(int(p[2]))
   def dict child={"name":name,"pid":int(p[0]),"done":false,"code":-1}
   s["children"]=s["children"].append(child)
   child
}

fn poll(dict p) bool {
   if p.get("done",true) { return true }
   def ptr status=zalloc(4)
   if !status { return false }
   defer { free(status) }
   def int got=child_wait(int(p["pid"]),status,1)
   if got==0 { return false }
   p["done"]=true
   if got<0 { p["code"]=-1 }
   else {
      def int raw=load32(status,0)
      p["code"]=(raw&127)!=0 ? 128+(raw&127) : ((raw>>8)&255)
   }
   true
}

fn wait_exit(dict p,int ms) bool {
   def int start=clock.ticks()
   while clock.since_ms(start)<ms {
      if poll(p) { return true }
      os.msleep(25)
   }
   poll(p)
}

fn alive_required(dict s) bool {
   for p in s["children"] {
      if ["source","manager","receiver","Xvfb","sway","x11-trace"].contains(p["name"]) && poll(p) {
         return fail(s,p["name"]+" exited "+to_str(p["code"])+"; see "+work_file(s,p["name"]+".log"))
      }
   }
   true
}

fn events(dict s) list {
   def str raw=read_text(receiver_file(s,"events.jsonl"))
   def list lines=str.split(raw,"\n")
   mut list out=[]
   ;; Only complete lines are published by the independent receiver.
   mut int i=0
   while i+1<lines.len {
      def str line=lines.get(i,"")
      i+=1
      if line=="" { continue }
      def decoded=json_try_decode(line)
      if !decoded.get("ok",false) {
         _=fail(s,"Malformed complete receiver event: "+line)
         return []
      }
      out=out.append(decoded["value"])
   }
   out
}

fn find_event(dict s,str name) any {
   def list all=events(s)
   mut int i=int(s["event_offset"])
   while i<all.len {
      def item=all.get(i,{})
      if item.get("event","")==name { return item }
      i+=1
   }
   nil
}

fn hexid(int n) str { "0x"+str.to_hex(n) }

fn sample(dict s,str phase) dict {
   def ptr d=s["display"]
   def ptr p=zalloc(40)
   if !p { _=fail(s,"XQueryPointer buffer") return {} }
   defer { free(p) }
   if XQueryPointer(d,XDefaultRootWindow(d),p,p+8,p+16,p+20,p+24,p+28,p+32)==0 {
      _=fail(s,"XQueryPointer on private display")
      return {}
   }
   def int owner=int(XGetSelectionOwner(d,XInternAtom(d,cstr("XdndSelection"),0)))
   def dict record={"phase":phase,"pointer":[load32(p,16),load32(p,20)],
      "child":hexid(int(load64(p,8))),"button_mask":hexid(int(load32(p,32))),"xdnd_selection_owner":hexid(owner)}
   if !is_ok(os.file_append(work_file(s,"pointer.jsonl"),json_encode(record)+"\n")) { _=fail(s,"pointer log") }
   record
}

;; xwininfo runs with the private DISPLAY. Its tree supplies candidate XIDs;
;; a second call verifies that the named / sized client is actually mapped.
fn xwindow(dict s,str name,bool manager) any {
   def str tree=command(s,["xwininfo","-root","-tree"])
   for raw in str.split(tree,"\n") {
      def str line=str.strip(raw)
      if !str.startswith(line,"0x") { continue }
      def int q=str.find(line,"\"")
      if q<0 { continue }
      def str rest=str.str_slice(line,q+1,line.len)
      def int end=str.find(rest,"\"")
      if end<0 { continue }
      def str title=str.str_slice(rest,0,end)
      if !manager && title!=name { continue }
      def str id=str.split_words(line)[0]
      for geom in str.split_words(str.str_slice(rest,end+1,rest.len)) {
         def int cross=str.find(geom,"x")
         def int plus=str.find(geom,"+")
         if cross<=0 || plus<=cross { continue }
         def int w=str.atoi(str.str_slice(geom,0,cross))
         def int h=str.atoi(str.str_slice(geom,cross+1,plus))
         if w<=0 || h<=0 || (manager && (w!=1100 || h!=750)) { continue }
         def str info=command(s,["xwininfo","-id",id])
         if str.find(info,"Map State: IsViewable")>=0 {
            return [str.parse_int(str.str_slice(id,2,id.len),16),w,h]
         }
      }
   }
   nil
}

fn tree_node(any n,dict criteria) any {
   if !is_dict(n) { return nil }
   mut bool matches=true
   for key in criteria.keys() {
      if n.get(key,nil)!=criteria[key] { matches=false break }
   }
   if matches && (criteria.contains("id") || int(n.get("pid",0))>0) { return n }
   for key in ["nodes","floating_nodes"] {
      for child in n.get(key,[]) {
         def hit=tree_node(child,criteria)
         if is_dict(hit) { return hit }
      }
   }
   nil
}

fn sway_tree(dict s,dict criteria) any {
   tree_node(json_decode(command(s,["swaymsg","-r","-t","get_tree"])),criteria)
}

fn sway(dict s,str action) bool {
   def result=json_decode(command(s,["swaymsg","-r",action]))
   if !is_list(result) || result.len==0 { return fail(s,"Sway action failed: "+action) }
   for row in result { if !row.get("success",false) { return fail(s,"Sway action failed: "+action) } }
   s["error"]==""
}

fn find_socket(dict s,str prefix) str {
   for leaf in fs.list_dir(s["runtime"]) {
      if !str.startswith(leaf,prefix) || str.endswith(leaf,".lock") { continue }
      def str p=path.join(s["runtime"],leaf)
      if run_capture(["test","-S",p],[],nil,false).get("ok",false) { return p }
   }
   ""
}

fn probe(dict s,str kind,any value) any {
   if kind=="file" { return os.file_exists(value) }
   if kind=="text" { return str.strip(read_text(value)) }
   if kind=="event" { return find_event(s,value) }
   if kind=="log" { return str.find(read_text(value[0]),value[1])>=0 }
   if kind=="socket" { return find_socket(s,value) }
   if kind=="xwindow" { return xwindow(s,value[0],value[1]) }
   if kind=="tree" { return sway_tree(s,value) }
   if kind=="owner" { return sample(s,"completion").get("xdnd_selection_owner","")=="0x0" }
   if kind=="seat" {
      def seats=json_decode(command(s,["swaymsg","-r","-t","get_seats"]))
      if is_list(seats) { for seat in seats { if (int(seat.get("capabilities",0))&3)==3 { return true } } }
   }
   nil
}

fn wait_for(dict s,str kind,any value,str label,int ms=30000) any {
   def int start=clock.ticks()
   while clock.since_ms(start)<ms {
      if s["error"]!="" || !alive_required(s) { return nil }
      def got=probe(s,kind,value)
      if s["error"]!="" { return nil }
      if got && (!is_str(got) || got.len>0) { return got }
      os.msleep(25)
   }
   _=fail(s,"Timeout: "+label)
   nil
}

fn prepare(dict s,dict a) bool {
   def str root=repo_root()
   if root=="" { return fail(s,"Run from within the Nytrix repository") }
   s["repo"]=root
   def str out=absolute(a["output"])
   if !run_capture(["mkdir","-p",out+"/cache"],[],nil,false).get("ok",false) { return fail(s,"Cannot create output directory") }
   def work=run_capture(["mktemp","-d",out+"/"+a["backend"]+"-"+a["mode"]+"-XXXXXX"],[],nil,false)
   if !work.get("ok",false) { return fail(s,"Cannot create work directory") }
   s["work"]=str.strip(work["stdout"])
   def runtime=run_capture(["mktemp","-d","/tmp/nyxd-XXXXXX"],[],nil,false)
   if !runtime.get("ok",false) { return fail(s,"Cannot create private runtime") }
   s["runtime"]=str.strip(runtime["stdout"])
   def str w=s["work"]
   if !run_capture(["mkdir","-p",w+"/tmp",w+"/files",w+"/home",w+"/cwd/build/cache"],[],nil,false).get("ok",false) {
      return fail(s,"Cannot create fixture directories")
   }
   if !run_capture(["ln","-s",root+"/etc",w+"/cwd/etc"],[],nil,false).get("ok",false) { return fail(s,"Cannot link isolated assets") }
   def str fixture=w+"/files/actual file # ü.txt"
   s["fixture"]=fixture
   ;; Build the URI oracle independently of the drag backend's fileuri API.
   def str uri="file://"+str.str_replace(encoding.percent_encode(fixture),"%2F","/")
   s["uri"]=uri
   s["payload"]=uri+"\r\n"
   if !write_text(s,fixture,CONTENTS) || !write_text(s,w+"/uris",s["payload"]) { return false }
   s["env"]={"HOME":w+"/home","XDG_RUNTIME_DIR":s["runtime"],"TMPDIR":w+"/tmp",
      "XDG_CONFIG_HOME":w+"/config","XDG_CACHE_HOME":w+"/xdg-cache","XDG_DATA_HOME":w+"/data",
      "NYTRIX_CACHE_DIR":out+"/cache","NYTRIX_ROOT":root,"NY_UI_BACKEND":a["backend"],"GDK_BACKEND":a["backend"],
      "NY_EXTERNAL_DRAG_DIR":w,"NY_MANAGER_ROOT":w+"/files","NY_EDITOR_START_W":"1100","NY_EDITOR_START_H":"750",
      "NYTRIX_AUTO_DUMP":"0","NY_DRIVER_OUTPUT_W":"1600","NY_DRIVER_OUTPUT_H":"900",
      "NY_EXTERNAL_DRAG_APP_POLL":a["app-like-poll"] ? "1" : "0"}
   s["ny"]=absolute(a["ny"])
   if a["manager"]!="" { s["source_bin"]=absolute(a["manager"]) }
   elif a["source-bin"]!="" { s["source_bin"]=absolute(a["source-bin"]) }
   print("Private external drag fixture:",w)
   true
}

;; Compile once, sequentially, before starting the private compositor. Native
;; binaries keep real client pids and leave no compiler child to terminate.
fn build_helper(dict s,dict a,str source,str name) str {
   def str bin=work_file(s,name)
   def str output=command(s,[s["ny"],"--native-only",a["opt"],"--warn=none","--no-progress",
      "--run=none","--output="+bin,path.join(s["repo"],source)],600)
   _=write_text(s,work_file(s,name+"-build.log"),output)
   s["error"]=="" && fs.is_file(bin) ? bin : ""
}

fn build_helpers(dict s,dict a) bool {
   if a["manager"]=="" && a["source-bin"]=="" {
      s["source_bin"]=build_helper(s,a,BASE+"external-file-drag-source.ny","source-bin")
      if s["source_bin"]=="" { return fail(s,"Native source build failed") }
   }
   s["receiver_bin"]=build_helper(s,a,BASE+"external-file-drag-receiver.ny","receiver-bin")
   if s["receiver_bin"]=="" { return fail(s,"Native receiver build failed") }
   if a["x11-trace"] {
      s["trace_bin"]=build_helper(s,a,BASE+"external-file-drag-x11-trace.ny","x11-trace-bin")
      if s["trace_bin"]=="" { return fail(s,"Native trace build failed") }
   }
   if a["backend"]=="wayland" {
      s["driver"]=build_helper(s,a,"etc/labs/ytool.ny","seat-bin")
      if s["driver"]=="" { return fail(s,"Native seat driver build failed") }
   }
   true
}

fn setup_x11(dict s,dict a) bool {
   ;; -displayfd asks Xvfb for an unused display; stdout is the private
   ;; readiness fd, not a host DISPLAY or a hard-coded display number.
   if spawn(s,["Xvfb","-displayfd","1","-screen","0","1600x900x24","-nolisten","tcp"],
      "Xvfb","",{},work_file(s,"display")).len==0 { return false }
   def number=wait_for(s,"text",work_file(s,"display"),"Xvfb display")
   if !is_str(number) || number=="" { return false }
   for i in range(number.len) {
      if load8(number,i)<48 || load8(number,i)>57 { return fail(s,"Invalid private display number") }
   }
   def str display=":"+number
   s["env"]["DISPLAY"]=display
   def ptr d=XOpenDisplay(cstr(display))
   if !d { return fail(s,"Private X11 connection") }
   s["display"]=d
   if a["x11-trace"] {
      if spawn(s,[s["trace_bin"]],"x11-trace","",{"NY_DND_TRACE_DISPLAY":display}).len==0 { return false }
      if !wait_for(s,"log",[work_file(s,"x11-trace.log"),"TRACE-READY"],"XRecord initialized",5000) { return false }
   }
   true
}

fn suffix_for(int i) str { i==0 ? "" : "-"+to_str(i+1) }

fn seat_script(dict s,dict a) str {
   def str w=s["work"]
   mut str script=""
   if a["manager"]!="" {
      def int px=40+int(a["row"][0]),py=80+int(a["row"][1])
      for i in range(int(a["repeat"])) {
         def str suffix=suffix_for(i)
         script+="wait_file "+w+"/go"+suffix+"\nmove "+to_str(px)+" "+to_str(py)+"\nsleep 0.3\n"
         if a["preselect"] { script+="down\nsleep 0.12\nup\nsleep 0.5\n" }
         script+="down\nsleep "+(a["rapid"] ? "0.02" : "0.15")+"\nmove "+to_str(px+40)+" "+to_str(py)+
            "\nsleep "+(a["rapid"] ? "0.02" : "0.35")+"\nlog DRAG-HELD"+suffix+"\nwait_file "+w+"/cross"+suffix+
            "\nmove 1300 220\nsleep 0.15\n"
         if !a["stationary"] { script+="move 1320 220\n" }
         script+="log DRAG-OUTSIDE"+suffix+"\nwait_file "+w+"/release"+suffix+"\nup\nsleep 0.3\n"
      }
   } else {
      script="wait_file "+w+"/go\nmove 210 200\nsleep 0.3\nmove 220 200\nwait_file "+w+
         "/pointer\nsleep 0.3\ndown\nwait_file "+w+"/press\nmove 320 210\nsleep 0.25\nmove 920 220\nwait_file "+w+"/started\n"
      if !a["stationary"] { script+="move 940 220\n" }
      script+="wait_file "+w+"/release\nup\nsleep 0.3\n"
   }
   script
}

fn setup_wayland(dict s,dict a) bool {
   def str config=work_file(s,"sway.conf")
   if !write_text(s,config,"output * mode 1600x900 scale 1\nxwayland disable\nfocus_follows_mouse no\n"+
      "seat seat0 fallback true\ndefault_border none\ndefault_floating_border none\n") { return false }
   def dict e=s["env"]
   e["WLR_BACKENDS"]="headless" e["WLR_RENDERER"]="pixman" e["WLR_HEADLESS_OUTPUTS"]="1" e["WLR_LIBINPUT_NO_DEVICES"]="1"
   if spawn(s,["sway","--config",config],"sway","",a["wayland-trace"] ? {"WAYLAND_DEBUG":"server"} : {}).len==0 { return false }
   def socket=wait_for(s,"socket","wayland-","Wayland socket")
   def ipc=wait_for(s,"socket","sway-ipc.","Sway socket")
   if !is_str(socket) || !is_str(ipc) || socket=="" || ipc=="" { return false }
   e["WAYLAND_DISPLAY"]=path.basename(socket) e["SWAYSOCK"]=ipc
   print(command(s,[s["driver"],"wayland","probe"],45))
   if s["error"]!="" { return false }
   def str script=work_file(s,"seat.script")
   if !write_text(s,script,seat_script(s,a)) { return false }
   s["seat"]=spawn(s,[s["driver"],"wayland","run",script],"seat")
   if s["seat"].len==0 { return false }
   !!wait_for(s,"seat",nil,"virtual seat created")
}

fn start_clients(dict s,dict a) bool {
   if a["manager"]!="" {
      s["source"]=spawn(s,[s["source_bin"],a["manager-layout"]=="standalone" ? "--files" : "--browse",
         work_file(s,"files"),a["backend"]=="x11" ? "-gl" : "-vk"],"manager",work_file(s,"cwd"))
   } else {
      s["source"]=spawn(s,[s["source_bin"]],"source")
      if s["source"].len==0 || !wait_for(s,"file",work_file(s,"ready"),"public source mapped",90000) { return false }
   }
   if s["source"].len==0 { return false }
   s["receiver"]=spawn(s,[s["receiver_bin"],"--out",work_file(s,"receiver"),"--mode",a["mode"]],"receiver")
   s["receiver"].len>0 && !!wait_for(s,"file",receiver_file(s,"ready"),"independent GTK receiver")
}

fn move(dict s,int x,int y) {
   _=XTestFakeMotionEvent(s["display"],0,x,y,0)
   _=XFlush(s["display"])
   os.msleep(120)
}

fn button(dict s,bool down) {
   _=XTestFakeButtonEvent(s["display"],1,down ? 1 : 0,0)
   _=XFlush(s["display"])
   os.msleep(120)
}

fn shot(dict s,dict a,str name,int xid=0) {
   if a["manager"]=="" { return }
   def str image=work_file(s,"manager-"+name+".png")
   if a["backend"]=="x11" { _=command(s,["import","-window",hexid(xid),image]) }
   else { _=command(s,["grim","-g","40,80 1100x750",image]) }
}

fn negotiation(dict s,dict a) any {
   def motion=wait_for(s,"event","motion","GTK drag motion",int(a["timeout"]))
   if !is_dict(motion) { return nil }
   print("GDK negotiation:",motion)
   def ack=wait_for(s,"event",a["mode"]=="move-only" ? "move-rejected" : "copy-accepted",
      "GTK action negotiation",int(a["timeout"]))
   is_dict(ack) ? motion : nil
}

fn validate_drop(dict s,dict a,dict motion) bool {
   if motion.get("targets",[])!=["text/uri-list"] || int(motion.get("actions",0))!=2 {
      return fail(s,"Expected URI-list and COPY-only negotiation: "+to_str(motion))
   }
   if a["mode"]=="move-only" {
      os.msleep(800)
      if os.file_exists(receiver_file(s,"result.json")) || is_dict(find_event(s,"drop")) {
         return fail(s,"COPY-only source must reject MOVE-only receiver without a drop")
      }
   } else {
      if !wait_for(s,"file",receiver_file(s,"result.json"),"GTK actual file data",int(a["timeout"])) { return false }
      def result=json_decode(read_text(receiver_file(s,"result.json")))
      def str hex=encoding.hex_encode(ptr_add(CONTENTS,0),CONTENTS.len)
      if !is_dict(result) || result.get("mime","")!="text/uri-list" || int(result.get("selected",0))!=2 ||
         result.get("uris",[])!=[s["uri"]] || result.get("files",[])!=[{"path":s["fixture"],"bytes":hex}] {
         return fail(s,"Unexpected GTK file result: "+to_str(result))
      }
      def str raw=read_text(receiver_file(s,"payload"))
      mut int n=raw.len
      while n>0 && load8(raw,n-1)==0 { n-=1 }
      if str.str_slice(raw,0,n)!=s["payload"] { return fail(s,"Exact URI payload mismatch") }
      if a["mode"]=="metadata" && !is_dict(find_event(s,"metadata")) { return fail(s,"Missing pre-drop selection read") }
      print("GTK result:",result)
   }
   read_text(s["fixture"])==CONTENTS || fail(s,"Drag modified the source fixture")
}

fn x11_gesture(dict s,dict a) bool {
   def src=wait_for(s,"xwindow",[SOURCE_TITLE,a["manager"]!=""],"source X window")
   def dst=wait_for(s,"xwindow",[RECEIVER_TITLE,false],"GTK X window")
   if !is_list(src) || !is_list(dst) { return false }
   print("source/target",src,dst)
   def ptr d=s["display"]
   def int sx=40,sy=80,tx=a["manager"]!="" ? 1180 : 740,ty=100
   _=XMoveWindow(d,src[0],sx,sy)
   _=XMoveWindow(d,dst[0],tx,ty)
   _=XRaiseWindow(d,src[0])
   if a["unmapped-cover"] {
      if !XCreateSimpleWindow(d,XDefaultRootWindow(d),tx,ty,dst[1],dst[2],0,0,0) { return fail(s,"Unmapped cover") }
   }
   _=XSetInputFocus(d,src[0],2,0)
   _=XFlush(d)
   os.msleep(800)
   if a["manager"]!="" { os.msleep(1200) shot(s,a,"before",src[0]) }
   def int px=a["manager"]!="" ? int(a["row"][0]) : 180
   def int py=a["manager"]!="" ? int(a["row"][1]) : 120
   move(s,sx+px,sy+py)
   if a["manager"]!="" && a["preselect"] { button(s,true) button(s,false) os.msleep(500) }
   button(s,true)
   s["x11_held"]=true
   _=sample(s,"press")
   if a["manager"]=="" && !wait_for(s,"file",work_file(s,"press"),"source pointer press") { return false }
   move(s,sx+px+40,sy+py)
   os.msleep(350)
   shot(s,a,"held",src[0])
   _=sample(s,"held-inside")
   move(s,tx+120,ty+120)
   if a["manager"]=="" {
      if !wait_for(s,"file",work_file(s,"started"),"source native handoff") { return false }
      if read_text(work_file(s,"started"))!="true" { return fail(s,"Native source did not start") }
   }
   if !a["stationary"] { move(s,tx+140,ty+120) }
   shot(s,a,"outside",src[0])
   _=sample(s,"outside")
   def motion=negotiation(s,a)
   os.msleep(250)
   _=sample(s,"before-release")
   button(s,false)
   s["x11_held"]=false
   _=sample(s,"released")
   shot(s,a,"released",src[0])
   if !is_dict(motion) || !validate_drop(s,a,motion) { return false }
   !!wait_for(s,"owner",nil,"native Xdnd selection released",int(a["timeout"]))
}

fn wayland_gestures(dict s,dict a) bool {
   def dst=wait_for(s,"tree",{"name":RECEIVER_TITLE},"GTK toplevel mapped")
   def src=wait_for(s,"tree",a["manager"]!="" ? {"pid":s["source"]["pid"]} : {"name":SOURCE_TITLE},
      "native Wayland source toplevel mapped",45000)
   if !is_dict(dst) || !is_dict(src) { return false }
   def str source_id="[con_id="+to_str(src["id"])+"]"
   def str dest_id="[con_id="+to_str(dst["id"])+"]"
   def str size=a["manager"]!="" ? "1100 height 750" : "480 height 300"
   def str tx=a["manager"]!="" ? "1180" : "740"
   if !sway(s,source_id+" floating enable, border none, resize set width "+size+", move position 40 80") ||
      !sway(s,dest_id+" floating enable, border none, resize set width 360 height 320, move position "+tx+" 100") ||
      !sway(s,source_id+" focus") { return false }
   os.msleep(a["manager"]!="" ? 1500 : 200)
   if a["manager"]!="" {
      def moved=sway_tree(s,{"id":src["id"]})
      if !is_dict(moved) || moved["rect"]["x"]!=40 || moved["rect"]["y"]!=80 { return fail(s,"Manager positioning") }
      shot(s,a,"before")
   }
   for i in range(int(a["repeat"])) {
      def str suffix=suffix_for(i)
      if i>0 { s["event_offset"]=events(s).len }
      if !write_text(s,work_file(s,"go"+suffix),"") { return false }
      if a["manager"]!="" {
         if !wait_for(s,"log",[work_file(s,"seat.log"),"DRAG-HELD"+suffix],"Wayland held gesture") { return false }
         if !a["rapid"] { shot(s,a,"held"+suffix) }
         if !write_text(s,work_file(s,"cross"+suffix),"") { return false }
         if !wait_for(s,"log",[work_file(s,"seat.log"),"DRAG-OUTSIDE"+suffix],"Wayland outside gesture") { return false }
         shot(s,a,"outside"+suffix)
      } else {
         if !wait_for(s,"file",work_file(s,"started"),"Wayland source native handoff") { return false }
         if read_text(work_file(s,"started"))!="true" { return fail(s,"Native Wayland source did not start") }
      }
      def motion=negotiation(s,a)
      if !write_text(s,work_file(s,"release"+suffix),"") { return false }
      if i==int(a["repeat"])-1 {
         if !wait_exit(s["seat"],15000) || s["seat"]["code"]!=0 { return fail(s,"Virtual seat driver") }
      } else { os.msleep(500) }
      shot(s,a,"released"+suffix)
      if !is_dict(motion) || !validate_drop(s,a,motion) { return false }
      if i<int(a["repeat"])-1 && a["mode"]!="move-only" {
         def str archive="-"+to_str(i+1)
         if !is_ok(os.file_rename(receiver_file(s,"result.json"),receiver_file(s,"result"+archive+".json"))) ||
            !is_ok(os.file_rename(receiver_file(s,"payload"),receiver_file(s,"payload"+archive))) {
            return fail(s,"Archive repeated gesture results")
         }
      }
      print("WAYLAND-GESTURE-"+to_str(i+1)+"-OK")
   }
   true
}

fn exercise(dict s,dict a) bool {
   if !prepare(s,a) || !build_helpers(s,a) { return false }
   if !(a["backend"]=="x11" ? setup_x11(s,a) : setup_wayland(s,a)) { return false }
   if !start_clients(s,a) { return false }
   if !(a["backend"]=="x11" ? x11_gesture(s,a) : wayland_gestures(s,a)) { return false }
   if a["manager"]=="" {
      if !write_text(s,work_file(s,"quit"),"") || !wait_exit(s["source"],15000) || s["source"]["code"]!=0 {
         return fail(s,"Native source exit")
      }
   }
   if poll(s["receiver"]) { return fail(s,"GTK target did not remain alive") }
   s["error"]==""
}

fn cleanup(dict s) bool {
   def ptr d=s.get("display",0)
   if d {
      if s.get("x11_held",false) { button(s,false) }
      _=XCloseDisplay(d)
      s["display"]=0
   }
   def list children=s["children"]
   mut int i=children.len-1
   while i>=0 {
      def dict p=children[i]
      if !poll(p) {
         _=child_signal(p["pid"],15)
         if !wait_exit(p,3000) {
            _=child_signal(p["pid"],9)
            _=wait_exit(p,3000)
         }
      }
      print(p["name"]+": exit "+to_str(p["code"]))
      i-=1
   }
   mut bool unchanged=true
   if s.get("fixture","")!="" {
      unchanged=os.file_exists(s["fixture"]) && read_text(s["fixture"])==CONTENTS
      if !write_text(s,work_file(s,"source-unchanged.json"),json_encode({"unchanged":unchanged})) { unchanged=false }
   }
   if s.get("runtime","")!="" {
      ;; Only the mktemp-created runtime, never the caller's runtime.
      def str rt=s["runtime"]
      if str.startswith(rt,"/tmp/nyxd-") {
         if !run_capture(["rm","-rf","--",rt],[],nil,false).get("ok",false) { _=fail(s,"Cannot clean private runtime "+rt) }
      }
   }
   unchanged || fail(s,"Source fixture was modified during drag")
}

@effects(all)
fn main() int {
   def dict a=parse_options()
   if a.len==0 { usage() return 2 }
   def dict s={"children":[],"error":"","event_offset":0,"display":0}
   mut bool ok=false
   try {
      ok=exercise(s,a)
   } catch error {
      _=fail(s,"Regression failed: "+to_str(error))
   }
   def bool clean=cleanup(s)
   if !ok || !clean || s["error"]!="" { return 1 }
   print("EXTERNAL-FILE-DRAG-OK",a["backend"],a["mode"])
   0
}

os.exit(main())
