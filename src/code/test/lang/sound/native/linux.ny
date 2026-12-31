;; Real Linux audio-server/plug-in acceptance. No physical MIDI or speakers
;; are required. The private sink is removed on exit; the default is unchanged.
;;
;;   ny src/code/test/lang/sound/native/linux.ny
use core
use core.str as str
use core.mem as mem
use core.os (env,file_read,file_write,file_append,file_exists,monotonic_ns,msleep,pid,run_capture,exit)
use core.os.fs as fs
use core.os.io as io
use core.comp.tools.project.files as files

extern "" {
   fn _c_kill(i32 pid,i32 sig) i32 as "kill"
   fn _c_chdir(ptr path) i32 as "chdir"
}

mut list BG=[]
mut str SINK_MODULE=""
mut str SINK_NAME=""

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

fn _envprefix(list envargs,list argv) list {
   mut out=["/usr/bin/env"]
   for v in envargs { out=out.append(to_str(v)) }
   for a in argv { out=out.append(to_str(a)) }
   out
}

fn _run(list argv,list envargs=[],int seconds=120) dict {
   files.run(_envprefix(envargs,argv),seconds)
}

fn _stop_all_bg() {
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

fn _cleanup() {
   _stop_all_bg()
   if SINK_MODULE!="" {
      _=files.run(["pactl","unload-module",SINK_MODULE],30)
      SINK_MODULE=""
   }
}

fn _fail(str why) any {
   _cleanup()
   files.fail(why,1)
}

fn _must(list argv,list envargs=[],int seconds=120) dict {
   def dict r=_run(argv,envargs,seconds)
   if int(r.get("code",1))!=0 {
      _fail(str.join(argv," ")+" failed: "+to_str(r.get("stdout","")))
   }
   r
}

fn _run_to_log(list argv,list envargs,str log,int seconds=180) dict {
   def dict r=_run(argv,envargs,seconds)
   _put(log,to_str(r.get("stdout","")))
   if int(r.get("code",1))!=0 {
      _fail(str.join(argv," ")+" failed: "+to_str(r.get("stdout","")))
   }
   r
}

fn _must_contains(str path,str needle) {
   if !str.str_contains(_get(path),needle) {
      _fail(path+" missing "+needle+": "+_get(path))
   }
}

fn _line_present(str text,str prefix) bool {
   for line in str.split(text,"\n") {
      if str.startswith(to_str(line),prefix) { return true }
   }
   false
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

fn _stop(dict handle) int {
   def int pid=int(handle.get("pid",-1))
   if pid>0 && _alive(pid) {
      _= _c_kill(pid,15)
      if !_wait_gone(pid,2000) { _= _c_kill(pid,9) _wait_gone(pid,1000) }
   }
   def any closed=io.close(handle.get("proc",0))
   def int code=is_ok(closed) ? str.atoi(to_str(unwrap(closed))) : 1
   _=thread_join(handle.get("thread",0))
   handle["done"]=true
   code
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

fn _pcm_report(str path,bool print_line) {
   def str data=_get(path)
   def int samples=int(data.len/2)
   def list peaks=_pcm_peaks(path)
   mut int active=0
   mut int peak=0
   for value in peaks {
      def int v=int(value)
      if v>20 { active+=1 }
      if v>peak { peak=v }
   }
   def str line="PCM frames "+to_str(samples)+" peak "+to_str(peak)+
   " active 100ms windows "+to_str(active)+" trailing peaks "+_tail(peaks,8)
   if print_line { print(line) }
   line
}

fn _main() int {
   def dict top=run_capture(["git","rev-parse","--show-toplevel"],[],nil,false)
   if int(top.get("code",1))!=0 { files.fail("cannot find repository root",1) }
   def str root=str.strip(to_str(top.get("stdout","")))
   if root!="" { _= _c_chdir(mem.cstr(root)) }
   def any ny_env=env("NYTRIX_TEST_NY")
   def str ny=ny_env==nil || to_str(ny_env)=="" ? "build/release/ny-full" : to_str(ny_env)
   def str base="src/code/test/lang/sound/native"
   files.make_dirs("build")
   def dict arch_run=run_capture(["uname","-m"],[],nil,false)
   def str arch=str.strip(to_str(arch_run.get("stdout","")))
   if arch!="x86_64" && arch!="aarch64" {
      print("Unsupported fixture architecture: "+arch)
      return 2
   }
   mut int nonce=0
   mut str out=""
   while out=="" {
      def str candidate="build/native-"+to_str(pid())+"-"+to_str(monotonic_ns()%100000)+"-"+to_str(nonce)
      if is_ok(fs.make_dir(candidate)) { out=candidate } else { nonce+=1 }
   }
   SINK_NAME="nytrix_"+to_str(pid())
   def dict module_run=_must(["pactl","load-module","module-null-sink",
         "sink_name="+SINK_NAME,"rate=48000","channels=2"],[])
   SINK_MODULE=str.strip(to_str(module_run.get("stdout","")))
   print("Evidence directory: "+out)
   for backend in ["pulse","pipewire"] {
      def str be=to_str(backend)
      def str dir=out+"/"+be
      files.make_dirs(dir+"/synth")
      _must(["cc","-std=c11","-O2","-Wall","-Wextra","-fPIC","-shared",
            base+"/gain.c","-o",dir+"/gain.clap"],[])
      def list audio_env=["NY_AUDIO_BACKEND="+be,"NY_AUDIO_PULSE_DEVICE="+SINK_NAME,
         "NY_AUDIO_PIPEWIRE_TARGET="+SINK_NAME,"NY_AUDIO_PULSE_TUNE=1"]
      _run_to_log([ny,"--run=jit","--no-progress","-O2",base+"/playback.ny","--",
            "--dir="+dir,"--backend="+be,"--mode=daw"],audio_env,dir+"/daw.log")
      _must_contains(dir+"/daw.log","DAW-NATIVE-LIVE-OK")
      def dict recorder=_bg(["parec","--device="+SINK_NAME+".monitor","--raw",
            "--format=s16le","--rate=48000","--channels=2","--latency-msec=20"],
         [],dir+"/synth.pcm")
      _run_to_log([ny,"--run=jit","--no-progress","-O2",base+"/playback.ny","--",
            "--dir="+dir+"/synth","--backend="+be,"--mode=synth"],audio_env,dir+"/synth.log")
      _must_contains(dir+"/synth.log","SYNTH-LIVE-OK")
      msleep(1000)
      _stop(recorder)
      def str pcm_line=_pcm_report(dir+"/synth.pcm",false)
      _put(dir+"/synth-pcm.log",pcm_line+"\n")
      def list peaks=_pcm_peaks(dir+"/synth.pcm")
      mut int active=0
      for value in peaks { if int(value)>20 { active+=1 } }
      if active<8 || peaks.len<3 || _max_tail(peaks,3)>=5 {
         _fail("synth PCM did not show active then silent audio")
      }
      print(pcm_line)
   }
   def str vst=out+"/vst3"
   files.make_dirs(vst+"/Native.vst3/Contents/"+arch+"-linux")
   _must(["cc","-std=c11","-O2","-Wall","-Wextra","-fPIC","-shared",
         base+"/vst3.c","-o",vst+"/Native.vst3/Contents/"+arch+"-linux/Native.so","-lX11"],[])
   _must(["cc","-std=c11","-O2","-Wall","-Wextra",base+"/vst3_click.c",
         "-o",vst+"/click","-lX11","-lXtst"],[])
   def list final_env=["NY_AUDIO_BACKEND=pulse","NY_AUDIO_PULSE_DEVICE="+SINK_NAME,
      "NY_AUDIO_PIPEWIRE_TARGET="+SINK_NAME,"NY_AUDIO_PULSE_TUNE=1"]
   _run_to_log(["xvfb-run","-a",ny,"--run=jit","--no-progress","-O2",
         base+"/vst3.ny","--","--dir="+vst],final_env,vst+"/run.log")
   _must_contains(vst+"/run.log","VST3-NATIVE-OK")
   _must_contains(vst+"/run.log","VST3-STATE-REJECTION-OK")
   _run_to_log(["xvfb-run","-a","-s","-screen 0 1280x1024x24",
         ny,"--run=jit","--no-progress","-O2",base+"/daw_ui.ny",
         ny,out+"/daw-ui",vst],final_env,out+"/daw-ui.log")
   _must_contains(out+"/daw-ui.log","DAW PCM frames")
   _must_contains(out+"/daw-ui.log","DAW-UI-LIVE-OK")
   _run_to_log(["xvfb-run","-a","-s","-screen 0 1280x1024x24",
         ny,"--run=jit","--no-progress","-O2",base+"/synth_ui.ny",
         ny,out+"/synth-ui",out+"/pulse/synth/instrument.nysynth"],
      final_env,out+"/synth-ui.log")
   _must_contains(out+"/synth-ui.log","SYNTH-UI-ROUNDTRIP-OK")
   _must_contains(out+"/synth-ui.log","SYNTH-UI-CLOSED-OK")
   def str midi="etc/labs/tests/code/probes/sound/midi-hardware-verify.ny"
   _run_to_log([ny,"--run=jit","--no-progress","-O2",midi,"--","--list"],
      final_env,out+"/midi-list.log")
   if _line_present(_get(out+"/midi-list.log"),"alsa:14:0  Midi Through:") {
      _run_to_log([ny,"--run=jit","--no-progress","-O2",midi,"--",
            "--input=alsa:14:0","--output=alsa:14:0","--mode=loopback","--software-test"],
         final_env,out+"/midi-loopback.log")
      _must_contains(out+"/midi-loopback.log","SOFTWARE MIDI LOOPBACK PASS")
      def dict reject=_run([ny,"--run=jit","--no-progress","-O2",midi,"--",
            "--input=alsa:14:0","--output=alsa:14:0","--mode=loopback"],
         final_env,180)
      _put(out+"/midi-physical-reject.log",to_str(reject.get("stdout","")))
      if int(reject.get("code",0))!=2 {
         _fail("software endpoint accepted as physical MIDI")
      }
      _must_contains(out+"/midi-physical-reject.log","SOFTWARE PORT")
   } else {
      print("SKIP: ALSA Midi Through port not available; no hardware claim.")
   }
   _cleanup()
   print("LINUX-NATIVE-OK ("+out+")")
   return 0
}

#main { exit(_main()) }
