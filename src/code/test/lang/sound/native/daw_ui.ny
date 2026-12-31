;; Run only inside isolated Xvfb with a private Pulse/PipeWire null sink.
;;
;;   ny src/code/test/lang/sound/native/daw_ui.ny NY OUT VST
use core
use core.str as str
use core.os (env,file_read,file_write,file_append,monotonic_ns,msleep,pid,run_capture)
use core.os.fs as fs
use core.os.io as io
use core.comp.tools.project.files as files

extern "" {
   fn _c_kill(i32 pid,i32 sig) i32 as "kill"
}

mut list BG=[]

fn _put(str path,str data) {
   match file_write(path,data) {
      ok(_) -> {}
      err(_) -> _fail("cannot write "+path)
   }
}

fn _get(str path) str {
   match file_read(path) {
      ok(text) -> { text }
      err(_) -> { "" }
   }
}

fn _proc_state(str path) str {
   def any read=file_read(path)
   if !is_ok(read) { return "" }
   def str text=to_str(unwrap(read))
   def int close=str.find_last(text,")")
   if close<0 || close+2>=text.len { return "" }
   def int at=close+2
   while at<text.len && load8(text,at)==32 { at+=1 }
   at<text.len ? str._substr(text,at,at+1) : ""
}

fn _alive(int pid) bool {
   def str state=_proc_state("/proc/"+to_str(pid)+"/stat")
   state!="" && state!="Z"
}

fn _wait_gone(int pid,int ms) bool {
   def int start=monotonic_ns()
   while monotonic_ns()-start<ms*1000000 {
      if !_alive(pid) { return true }
      msleep(10)
   }
   !_alive(pid)
}

fn _cleanup() {
   for handle in BG {
      if !bool(handle.get("done",false)) {
         def int pid=int(handle.get("pid",-1))
         if pid>0 && _alive(pid) { _= _c_kill(pid,15) }
      }
   }
   for handle in BG {
      if !bool(handle.get("done",false)) {
         def int pid=int(handle.get("pid",-1))
         if pid>0 && _alive(pid) { _= _c_kill(pid,9) }
         _=io.close(handle.get("proc",0))
         _=thread_join(handle.get("thread",0))
         handle["done"]=true
      }
   }
}

fn _fail(str why) any {
   _cleanup()
   files.fail(why,1)
}

fn _envprefix(list envargs,list argv) list {
   mut out=["/usr/bin/env"]
   for v in envargs { out=out.append(to_str(v)) }
   for a in argv { out=out.append(to_str(a)) }
   out
}

fn _run(list argv,list envargs=[],int seconds=60) dict {
   files.run(_envprefix(envargs,argv),seconds)
}

fn _must(list argv,list envargs=[],int seconds=60) dict {
   def dict r=_run(argv,envargs,seconds)
   if int(r.get("code",1))!=0 {
      _fail(str.join(argv," ")+" failed: "+to_str(r.get("stdout","")))
   }
   r
}

fn _drain_to(any proc,str path) any {
   mut bool first=true
   while true {
      def any chunk=io.recv(proc,4096)
      if !is_str(chunk) || to_str(chunk)=="" { break }
      if first {
         _=file_write(path,chunk)
         first=false
      } else {
         _=file_append(path,chunk)
      }
   }
   return 0
}

fn _bg(list argv,list envargs,str log) dict {
   def list full=_envprefix(envargs,argv)
   def any proc=io.spawn("/usr/bin/env",full)
   if is_int(proc) { _fail("cannot start "+str.join(argv," ")) }
   _=io.shutdown_send(proc)
   def any th=thread_spawn_call(_drain_to,[proc,log])
   def dict handle={"proc":proc,"thread":th,"pid":int(proc.get("pid",-1)),"done":false}
   BG=BG.append(handle)
   return handle
}

fn _finish(dict handle,int ms) int {
   def int pid=int(handle.get("pid",-1))
   if !_wait_gone(pid,ms) {
      _= _c_kill(pid,15)
      if !_wait_gone(pid,2000) { _= _c_kill(pid,9) _wait_gone(pid,1000) }
   }
   def any closed=io.close(handle.get("proc",0))
   def int code=is_ok(closed) ? str.atoi(to_str(unwrap(closed))) : 1
   _=thread_join(handle.get("thread",0))
   handle["done"]=true
   code
}

fn _stop(dict handle) int {
   def int pid=int(handle.get("pid",-1))
   if pid>0 && _alive(pid) {
      _= _c_kill(pid,15)
      if !_wait_gone(pid,2000) { _= _c_kill(pid,9) _wait_gone(pid,1000) }
   }
   return _finish(handle,100)
}

fn _wait_log_contains(str path,str needle,dict app,int ms) {
   def int start=monotonic_ns()
   while monotonic_ns()-start<ms*1000000 {
      if str.str_contains(_get(path),needle) { return }
      if !_alive(int(app.get("pid",-1))) { break }
      msleep(100)
   }
   if !str.str_contains(_get(path),needle) {
      _fail("log "+path+" missing "+needle+": "+_get(path))
   }
}

fn _must_contains(str path,str needle) {
   if !str.str_contains(_get(path),needle) {
      _fail(path+" missing "+needle+": "+_get(path))
   }
}

fn _pcm_peaks(str path) list {
   def str data=_get(path)
   def int samples=int(data.len/2)
   mut list peaks=[]
   mut int at=0
   while at+9600<=samples {
      mut int peak=0
      mut int j=at
      while j<at+9600 {
         def int b0=load8(data,j*2)
         def int b1=load8(data,j*2+1)
         def int raw=b0 | (b1<<8)
         def int sample=raw>=32768 ? raw-65536 : raw
         def int value=sample<0 ? -sample : sample
         if value>peak { peak=value }
         j+=1
      }
      peaks=peaks.append(peak)
      at+=9600
   }
   peaks
}

fn _tail(list xs,int count) str {
   def int start=xs.len>count ? xs.len-count : 0
   mut list picked=[]
   for i in range(start,xs.len) { picked=picked.append(to_str(xs[i])) }
   "["+str.join(picked,", ")+"]"
}

fn _max_tail(list xs,int count) int {
   def int start=xs.len>count ? xs.len-count : 0
   mut int best=0
   for i in range(start,xs.len) {
      def int value=int(xs[i])
      if value>best { best=value }
   }
   best
}

#main {
   def list words=files.arguments()
   if words.len!=3 { files.fail("usage: daw_ui.ny NY OUT VST",2) }
   def str ny=to_str(words[0])
   def str out=to_str(words[1])
   def str vst=to_str(words[2])
   def str base="src/code/test/lang/sound/native"
   def any sink_raw=env("NY_AUDIO_PULSE_DEVICE")
   if sink_raw==nil || to_str(sink_raw)=="" {
      files.fail("NY_AUDIO_PULSE_DEVICE: private sink required",2)
   }
   def str sink=to_str(sink_raw)
   files.make_dirs(out)
   _must(["cc","-O2","-Wall","-Wextra",base+"/synth_input.c","-o",out+"/input","-lX11","-lXtst"])
   def list app_env=["-u","WAYLAND_DISPLAY","-u","WAYLAND_SOCKET",
      "NY_UI_BACKEND=x11","NY_UI_RENDER_BACKEND=gl","LIBGL_ALWAYS_SOFTWARE=1",
      "NYTRIX_FIXTURE_READY=1","NYTRIX_FIXTURE_TIMEOUT_MS=40000",
      "NY_AUDIO_BACKEND=pulse","NY_WINDOW_NAME=Nytrix Studio   /   DAW"]
   def list app_cmd=[ny,"--run=jit","--no-progress","-O2",
      "core/os/render/viewer/apps/daw/app.ny","--","--plugin",vst+"/Native.vst3",
      "2A112233445566778899AABBCCDDEEFF",vst+"/vst-song.nydaw",
      "--state",vst+"/gain.nyvst3state"]
   def dict app=_bg(app_cmd,app_env,out+"/app.log")
   _wait_log_contains(out+"/app.log","NYTRIX_FIXTURE_READY daw",app,30000)
   msleep(800)
   def dict recorder=_bg(["parec","--device="+sink+".monitor","--raw",
         "--format=s16le","--rate=48000","--channels=2","--latency-msec=20"],
      [],out+"/live.pcm")
   msleep(250)
   _must([out+"/input","key","space","150"],[],30)
   msleep(1600)
   _must([out+"/input","key","Escape","150"],[],30)
   msleep(800)
   _stop(recorder)
   _must([out+"/input","close"],[],30)
   def int code=_finish(app,45000)
   if code!=0 { _fail("DAW app exited with "+to_str(code)) }
   _must_contains(out+"/app.log","VST3-COMPONENT-RESTORED 0.25")
   _must_contains(out+"/app.log","VST3-CONTROLLER-RESTORED")
   def str pcm=_get(out+"/live.pcm")
   def int samples=int(pcm.len/2)
   def list peaks=_pcm_peaks(out+"/live.pcm")
   mut int active=0
   mut int peak=0
   for value in peaks {
      def int v=int(value)
      if v>20 { active+=1 }
      if v>peak { peak=v }
   }
   print("DAW PCM frames "+to_str(samples)+" peak "+to_str(peak)+
      " active windows "+to_str(active)+" trailing peaks "+_tail(peaks,5))
   if active<7 || peaks.len<10 || _max_tail(peaks,3)>=5 {
      _fail("DAW PCM did not show active then silent audio")
   }
   _cleanup()
   print("DAW-UI-LIVE-OK")
}
