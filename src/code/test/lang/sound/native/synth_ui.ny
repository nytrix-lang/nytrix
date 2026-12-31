;; Run inside an isolated Xvfb server. The outer runner sets the audio sink.
;;
;;   ny src/code/test/lang/sound/native/synth_ui.ny NY OUT PRESET
use core
use core.str as str
use core.math.parse.data.json as json
use core.os (env,file_read,file_write,file_append,file_exists,monotonic_ns,msleep,pid,run_capture)
use core.os.fs as fs
use core.os.io as io
use core.os.path as ospath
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
         if pid>0 && _alive(pid) {
            _= _c_kill(pid,9)
         }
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

fn _drain_to(any proc,str path) any {
   mut bool first=true
   while true {
      def any chunk=io.recv(proc,4096)
      if !is_str(chunk) || chunk=="" { break }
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
   def ptr mark=0
   _=mark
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

#main {
   def list words=files.arguments()
   if words.len!=3 { files.fail("usage: synth_ui.ny NY OUT PRESET",2) }
   def str ny=to_str(words[0])
   def str out=to_str(words[1])
   def str preset=to_str(words[2])
   def str base="src/code/test/lang/sound/native"
   files.make_dirs(out)
   _must(["cc","-O2","-Wall","-Wextra",base+"/synth_input.c","-o",out+"/input","-lX11","-lXtst"])
   _put(out+"/instrument.nysynth",_get(preset))
   def list app_env=["-u","WAYLAND_DISPLAY","NY_UI_BACKEND=x11","NY_UI_RENDER_BACKEND=gl",
      "LIBGL_ALWAYS_SOFTWARE=1","NY_SYNTH_MIDI=0","NYTRIX_FIXTURE_TIMEOUT_MS=40000",
      "NY_AUDIO_BACKEND=pulse"]
   def list app_cmd=[ny,"--run=jit","--no-progress","-O2",
      "core/os/render/viewer/apps/daw/app.ny","--","--legacy-synth",
      "--preset="+out+"/instrument.nysynth"]
   def dict app=_bg(app_cmd,app_env,out+"/app.log")
   _wait_log_contains(out+"/app.log","audio backend=pulse ok=true",app,30000)
   _must([out+"/input","key","5","250"],[],30)
   msleep(300)
   _must([out+"/input","click","745","490"],[],30)
   msleep(400)
   def any first=json.json_decode(_get(out+"/instrument.nysynth"))
   if !is_dict(first) { _fail("instrument preset is not JSON") }
   def dict first_doc=first
   if to_str(first_doc.get("preset",""))!="lofi" ||
   str.atoi(to_str(first_doc.get("octave",-1)))!=2 ||
   str.atof(to_str(first_doc.get("master",0)))<0.119 ||
   str.atof(to_str(first_doc.get("master",0)))>0.121 {
      _fail("unexpected initial synth preset: "+json.json_encode(first_doc))
   }
   print(json.json_encode(first_doc))
   _must([out+"/input","key","1","250"],[],30)
   msleep(300)
   _must([out+"/input","click","656","490"],[],30)
   msleep(300)
   _must([out+"/input","click","745","490"],[],30)
   msleep(300)
   def any second=json.json_decode(_get(out+"/instrument.nysynth"))
   if !is_dict(second) { _fail("instrument preset is not JSON after edit") }
   def dict second_doc=second
   def any effects_raw=second_doc.get("effects",{})
   if !is_dict(effects_raw) { _fail("missing synth effects") }
   def dict effects=effects_raw
   if to_str(second_doc.get("preset",""))!="lofi" ||
   str.atof(to_str(effects.get("crush",0)))<0.359 ||
   str.atof(to_str(effects.get("crush",0)))>0.361 {
      _fail("unexpected edited synth preset: "+json.json_encode(second_doc))
   }
   print("SYNTH-UI-ROUNDTRIP-OK")
   _must([out+"/input","key","a","1200"],[],60)
   msleep(400)
   _must([out+"/input","close"],[],30)
   def int code=_finish(app,45000)
   if code!=0 { _fail("DAW app exited with "+to_str(code)) }
   _cleanup()
   print("SYNTH-UI-CLOSED-OK")
}
