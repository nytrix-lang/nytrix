;; Desktop native benchmark suite for Nytrix (headless Vulkan + private headless OpenGL).
;;
;; Compiles etc/labs/editor.ny once into build/diagnostics/perf-opt/bin/editor
;; (reused unless --rebuild is passed), runs quiet serial scenarios with ZERO
;; desktop windows popping up, parses [studio:frame], [studio:pool], [scene:stage],
;; [FPS]/[fast-view], kernel peak RSS (/proc/VmHWM), and DRM GPU time
;; (/proc/<pid>/fdinfo), and writes desktop.json + desktop.csv.
use core
use core.str as str
use core.math as math
use core.math.parse.data.json as json
use core.os (args,getcwd,file_read,file_write,file_remove,file_exists,is_file,is_dir,monotonic_ns,msleep,uid,pid)
use core.os.path as ospath
use core.os.fs as fs
use core.comp.tools.project.files as files

fn _repo_root() str {
   mut str p=to_str(args()[0])
   if !ospath.is_abs(p) { p=getcwd()+"/"+p }
   mut str r=ospath.dirname(p)
   for i in range(4) { r=ospath.dirname(r) }
   r
}

fn _round(f64 v, int digits) f64 {
   mut f64 scale=1.0
   for i in range(digits) { scale=scale*10.0 }
   float(math.round(v*scale))/scale
}

fn _min_int(int a,int b) int { a<b ? a : b }

fn _max_int(int a,int b) int { a>b ? a : b }

fn _strip_ansi(str text) str {
   mut str out=""
   mut int i=0
   while i<text.len {
      if load8(text,i)==27 && i+1<text.len && load8(text,i+1)==91 {
         i+=2
         while i<text.len {
            def int c=load8(text,i)
            i+=1
            if (c>=65 && c<=90) || (c>=97 && c<=122) { break }
         }
      } else {
         out=out+str._substr(text,i,i+1)
         i+=1
      }
   }
   out
}

fn _parse_f64_token(str s) f64 {
   ;; atof handles leading spaces/signs; callers pass clean tokens
   str.atof(s)
}

fn _parse_int_token(str s) int {
   mut int i=0
   mut int sign=1
   while i<s.len && (load8(s,i)==32 || load8(s,i)==9) { i+=1 }
   if i<s.len && load8(s,i)==45 { sign=-1 i+=1 }
   mut int v=0
   while i<s.len {
      def int c=load8(s,i)
      if c<48 || c>57 { break }
      v=v*10+(c-48)
      i+=1
   }
   v*sign
}

fn _pct(list sorted_vals, f64 p) f64 {
   if sorted_vals.len==0 { return 0.0 }
   mut int idx=int(p*float(sorted_vals.len))
   if idx>sorted_vals.len-1 { idx=sorted_vals.len-1 }
   if idx<0 { idx=0 }
   float(sorted_vals[idx])
}

fn _round_up3(f64 v) f64 { _round(v,3) }

fn _ws_token(str line, int at) list {
   ;; returns [token, next_index]
   mut int i=at
   while i<line.len && (load8(line,i)==32 || load8(line,i)==9) { i+=1 }
   def int start=i
   while i<line.len && load8(line,i)!=32 && load8(line,i)!=9 { i+=1 }
   [str._substr(line,start,i),i]
}

fn _contains_ci(str hay,str needle) bool {
   str.str_contains(str.lower(hay),needle)
}

fn _starts_ci(str s,str prefix) bool {
   str.startswith(str.lower(s),prefix)
}

fn _extract_between(str s,str from,str to) str {
   def int a=str.find(s,from)
   if a<0 { return "" }
   def int start=a+from.len
   def int b=str.find_from(s,to,start)
   if b<0 { return "" }
   str._substr(s,start,b)
}

fn _parse_frame_line(str line) list {
   ;; [studio:frame] N vals... ; returns [n, vals] or []
   if !str.startswith(line,"[studio:frame]") { return [] }
   def list t0=_ws_token(line,14)
   def str ntok=to_str(t0[0])
   mut list vals=[]
   mut int at=int(t0[1])
   while vals.len<10 {
      def list t=_ws_token(line,at)
      def str tok=to_str(t[0])
      if tok=="" { break }
      ;; stop if non-numeric
      mut bool ok=false
      mut int k=0
      while k<tok.len {
         def int c=load8(tok,k)
         if (c>=48 && c<=57) || c==46 || c==45 || c==43 || c==101 || c==69 { ok=true }
         k+=1
      }
      if !ok { break }
      vals=vals.append(str.atof(tok))
      at=int(t[1])
   }
   [ _parse_int_token(ntok), vals ]
}

fn _parse_pool_line(str line) list {
   if !str.startswith(line,"[studio:pool]") { return [] }
   mut list ints=[]
   mut int at=13
   while ints.len<4 {
      def list t=_ws_token(line,at)
      def str tok=to_str(t[0])
      if tok=="" { return [] }
      ints=ints.append(_parse_int_token(tok))
      at=int(t[1])
   }
   ints
}

fn _parse_stage_line(str line) str {
   ;; regex ^\[\s*scene:stage\s*\]\s+(.*)$
   if line.len<2 || load8(line,0)!=91 { return "" }
   mut int i=1
   while i<line.len && (load8(line,i)==32 || load8(line,i)==9) { i+=1 }
   if !str.startswith(str._substr(line,i,line.len),"scene:stage") { return "" }
   i+=11
   while i<line.len && (load8(line,i)==32 || load8(line,i)==9) { i+=1 }
   if i>=line.len || load8(line,i)!=93 { return "" }
   i+=1
   while i<line.len && (load8(line,i)==32 || load8(line,i)==9) { i+=1 }
   if i>=line.len { return "" }
   str._substr(line,i,line.len)
}

fn _parse_fps_line(str line) list {
   ;; ^\[\s*FPS\s*\]\s+avg=([0-9.]+)\s+frames=(\d+) case-insensitive
   if line.len<5 || load8(line,0)!=91 { return [] }
   def int close=str.find(line,"]")
   if close<0 { return [] }
   def str head=str.strip(str._substr(line,1,close))
   if str.lower(head)!="fps" { return [] }
   def int avg_at=str.find(line,"avg=")
   if avg_at<0 { return [] }
   def int fr_at=str.find(line,"frames=")
   if fr_at<0 { return [] }
   def list ta=_ws_token(line,avg_at+4)
   def list tf=_ws_token(line,fr_at+7)
   [ str.atof(to_str(ta[0])), _parse_int_token(to_str(tf[0])) ]
}

fn _parse_fast_avg_line(str line) list {
   ;; ^\[\s*fast-view:avg_us\s*\]\s+begin=([0-9.]+)\s+draw=([0-9.]+)\s+end=([0-9.]+)
   if line.len<5 || load8(line,0)!=91 { return [] }
   def int close=str.find(line,"]")
   if close<0 { return [] }
   def str head=str.strip(str._substr(line,1,close))
   if str.lower(head)!="fast-view:avg_us" { return [] }
   def int b_at=str.find(line,"begin=")
   def int d_at=str.find(line,"draw=")
   def int e_at=str.find(line,"end=")
   if b_at<0 || d_at<0 || e_at<0 { return [] }
   def str bt=to_str(_ws_token(line,b_at+6)[0])
   def str dt=to_str(_ws_token(line,d_at+5)[0])
   def str et=to_str(_ws_token(line,e_at+4)[0])
   [str.atof(bt),str.atof(dt),str.atof(et)]
}

fn _ensure_editor(str root,str compiler,str bin_dir,str editor_bin,bool rebuild) bool {
   files.make_dirs(bin_dir)
   if file_exists(editor_bin) && !rebuild { return true }
   def list cmd=[compiler,"-O2","--native-only","--run=none","--no-progress","--warn=none","--output="+editor_bin,root+"/etc/labs/editor.ny"]
   print("[desktop] building editor: "+str.join(cmd," "))
   def int t0=monotonic_ns()
   def dict r=files.run(cmd,600)
   def f64 dt=float(monotonic_ns()-t0)/1000000000.0
   if int(r.get("code",1))!=0 {
      def str said=to_str(r.get("stdout",""))
      def int cut=said.len>4000 ? said.len-4000 : 0
      eprint(str._substr(said,cut,said.len))
      files.fail("editor build failed ("+to_str(r.get("code",1))+" ) in "+str.to_fixed(dt,1)+"s")
   }
   print("[desktop] editor built in "+str.to_fixed(dt,1)+"s -> "+editor_bin)
   true
}

fn _which(str name) str {
   def dict r=files.run(["/bin/sh","-c","command -v \"$1\"","sh",name],10)
   if int(r.get("code",1))!=0 { return "" }
   str.strip(to_str(r.get("stdout","")))
}

fn _monitor_script(str path) {
   def str body="""#!/bin/sh
to_ms="$1"
out="$2"
meta="$3"
shift 3
setsid "$@" > "$out" 2>&1 &
pid=$!
start=$(date +%s%N)
peak=-1
maxdrm=0
timedout=0
while kill -0 "$pid" 2>/dev/null; do
  hwm=""
  rss=""
  if [ -r "/proc/$pid/status" ]; then
    hwm=$(awk '/^VmHWM:/{print $2}' "/proc/$pid/status" 2>/dev/null)
    rss=$(awk '/^VmRSS:/{print $2}' "/proc/$pid/status" 2>/dev/null)
  fi
  val="$hwm"
  if [ -z "$val" ]; then val="$rss"; fi
  if [ -n "$val" ] && [ "$val" -gt "$peak" ] 2>/dev/null; then peak="$val"; fi
  drm=0
  if [ -d "/proc/$pid/fdinfo" ]; then
    for f in /proc/$pid/fdinfo/*; do
      if [ -r "$f" ] && grep -q '^drm-engine-gfx:' "$f" 2>/dev/null; then
        awk 'BEGIN{cid="";g=0;c=0} /^drm-client-id:/{cid=$2} /^drm-engine-gfx:/{g=$2} /^drm-engine-compute:/{c=$2} END{if(cid!="") print cid, g+c}' "$f"
      fi
    done | awk '{if($2>m[$1]) m[$1]=$2} END{s=0; for(k in m) s+=m[k]; print s+0}'
  fi > "$meta.drm.$$"
  if [ -r "$meta.drm.$$" ]; then drm=$(cat "$meta.drm.$$"); fi
  rm -f "$meta.drm.$$"
  if [ -n "$drm" ] && [ "$drm" -gt "$maxdrm" ] 2>/dev/null; then maxdrm="$drm"; fi
  now=$(date +%s%N)
  elapsed=$(( (now-start)/1000000 ))
  if [ "$elapsed" -ge "$to_ms" ]; then
    timedout=1
    kill -TERM -"$pid" 2>/dev/null || kill -TERM "$pid" 2>/dev/null
    sleep 0.4
    if kill -0 "$pid" 2>/dev/null; then
      kill -KILL -"$pid" 2>/dev/null || kill -KILL "$pid" 2>/dev/null
    fi
    break
  fi
  sleep 0.08
done
wait "$pid" 2>/dev/null
rc=$?
end=$(date +%s%N)
wall=$(awk -v s="$start" -v e="$end" 'BEGIN{printf "%.6f", (e-s)/1000000000}')
if [ "$timedout" -eq 1 ]; then rc=-1; fi
printf '%s %s %s %s\n' "$rc" "$wall" "$peak" "$maxdrm" > "$meta"
"""
   if !is_ok(file_write(path,body)) { files.fail("cannot write monitor script") }
}

fn _run_monitored(list argv,list env_args,f64 timeout_s,str work,str monitor) list {
   ;; returns [rc, combined, wall_s, rss_kb, drm_ms]
   def str tag=to_str(monotonic_ns())
   def str out_path=work+"/cap-"+tag+".out"
   def str meta_path=work+"/cap-"+tag+".meta"
   mut list cmd=["/bin/sh",monitor,to_str(int(timeout_s*1000.0)),out_path,meta_path,"/usr/bin/env"]
   for e in env_args { cmd=cmd.append(e) }
   for a in argv { cmd=cmd.append(a) }
   def int t0=monotonic_ns()
   def dict r=files.run(cmd,int(timeout_s)+15)
   def f64 wall_fallback=float(monotonic_ns()-t0)/1000000000.0
   mut int rc=-1
   mut f64 wall=wall_fallback
   mut int rss=-1
   mut int drm_ns=0
   if file_exists(meta_path) {
      def str meta=files.text(meta_path)
      def list toks=str.split(str.strip(meta)," ")
      if toks.len>=4 {
         rc=_parse_int_token(to_str(toks[0]))
         wall=str.atof(to_str(toks[1]))
         rss=_parse_int_token(to_str(toks[2]))
         drm_ns=_parse_int_token(to_str(toks[3]))
      }
   }
   mut str combined=""
   if file_exists(out_path) { combined=files.text(out_path) }
   _=file_remove(out_path)
   _=file_remove(meta_path)
   [rc, combined, wall, rss, float(drm_ns)/1000000.0]
}

fn _run_monitored_work(list argv,list env_args,f64 timeout_s,str work,str monitor) list {
   _run_monitored(argv,env_args,timeout_s,work,monitor)
}

fn _env_prefix(list extra) list {
   mut list out=["-u","DISPLAY","-u","WAYLAND_DISPLAY","-u","WAYLAND_SOCKET"]
   for e in extra { out=out.append(e) }
   out
}

fn _base_env(str width,str height) list {
   [
      "NY_UI_FULLSCREEN=0",
      "NY_UI_VSYNC=0",
      "NY_UI_WIDTH="+width,
      "NY_UI_HEIGHT="+height,
      "NY_UI_WINDOW_W="+width,
      "NY_UI_WINDOW_H="+height,
      "NY_SAVE=0",
      "NY_EDITOR_LSP=0",
      "NY_EDITOR_BOOT=0",
      "NY_BENCH=1",
      "NY_UI_STUDIO_BENCH=1",
      "NY_UI_FPS_LOG=1",
      "NY_SCENE_STAGE_TRACE=1",
      "NO_COLOR=1"
   ]
}

fn _run_scenario(dict spec,str root,str out_dir,str editor,str work,str monitor,bool include_audio) dict {
   def str name=to_str(spec["name"])
   def str backend=to_str(spec.get("backend","vk"))
   def int width=int(spec.get("width",1600)),height=int(spec.get("height",900))
   def str log_path=out_dir+"/"+name+".log"
   def list env_assign=_base_env(to_str(width),to_str(height))
   if !include_audio || !bool(spec.get("allow_audio",false)) {
      env_assign=env_assign.append("NY_AUDIO_BACKEND=none")
      env_assign=env_assign.append("PULSE_SERVER=no-audio")
   }
   def list spec_env=spec.get("env",[])
   for e in spec_env { env_assign=env_assign.append(to_str(e)) }
   mut list argv=[editor]
   def list spec_args=spec.get("args",[])
   for a in spec_args { argv=argv.append(to_str(a)) }
   def f64 timeout_s=float(spec.get("timeout_s",45))
   mut str gl_renderer=""
   mut list env_prefix=_env_prefix([])
   mut list result=[0,"",0.0,-1,0.0]
   if backend=="vk" {
      for e in ["NY_UI_BACKEND=none","NY_UI_HEADLESS=1","NY_UI_HEADLESS_GUI=1","NY_UI_OFFSCREEN_CAPTURE=1","NYTRIX_VK_ALLOW_HEADLESS=1","NY_UI_RENDER_FALLBACK=0","NY_VK_PROFILE_TRACE=1","NY_VK_PROFILE_EVERY=1000000","NY_VK_QUEUE_TIMESTAMPS=1"] {
         env_assign=env_assign.append(e)
      }
      mut list full_env=env_prefix
      for e in env_assign { full_env=full_env.append(e) }
      result=_run_monitored_work(argv,full_env,timeout_s,work,monitor)
   } elif backend=="gl" {
      env_assign=env_assign.append("NY_UI_BACKEND=wayland")
      env_assign=env_assign.append("NY_UI_RENDER_FALLBACK=0")
      def str weston=_which("weston")
      if weston!="" {
         ;; private headless weston
         ;; Keep the compositor and client in the same private runtime directory.
         def str runtime_dir=work+"/wayland"
         if !is_dir(runtime_dir) && int(files.run(["mkdir","-m","700",runtime_dir],5)["code"])!=0 {
            files.fail("cannot create private Wayland directory")
         }
         env_assign=env_assign.append("XDG_RUNTIME_DIR="+runtime_dir)
         def str sock="ny-bench-gl-"+to_str(pid())+"-"+to_str(int(monotonic_ns()/1000000)%100000)
         def str wlog=work+"/weston-"+sock+".log"
         def str start_cmd="unset DISPLAY WAYLAND_DISPLAY WAYLAND_SOCKET; setsid \"$1\" --backend=headless --renderer=gl --socket=\"$2\" --width=\"$3\" --height=\"$4\" --idle-time=0 > \"$5\" 2>&1 & echo $!"
         def dict sr=files.run(["/usr/bin/env","XDG_RUNTIME_DIR="+runtime_dir,"/bin/sh","-c",start_cmd,"sh",weston,sock,to_str(width),to_str(height),wlog],15)
         def int wpid=_parse_int_token(str.strip(to_str(sr.get("stdout",""))))
         def str sock_path=runtime_dir+"/"+sock
         mut f64 deadline=float(monotonic_ns())/1000000000.0+8.0
         while float(monotonic_ns())/1000000000.0<deadline {
            if file_exists(sock_path) { _=msleep(150) break }
            _=msleep(50)
         }
         if file_exists(wlog) {
            for line in str.split(files.text(wlog),"\n") {
               def int at=str.find(line,"GL renderer:")
               if at>=0 { gl_renderer=str.strip(str._substr(line,at+12,line.len)) break }
            }
         }
         if !file_exists(sock_path) {
            if wpid>0 { _=files.run(["kill","-9",to_str(wpid)],5) }
            files.fail("headless weston failed to create socket "+sock_path)
         }
         env_assign=env_assign.append("WAYLAND_DISPLAY="+sock)
         mut list full_env=env_prefix
         for e in env_assign { full_env=full_env.append(e) }
         result=_run_monitored_work(argv,full_env,timeout_s,work,monitor)
         if wpid>0 {
            _=files.run(["kill","-TERM",to_str(wpid)],5)
            _=msleep(200)
            _=files.run(["kill","-KILL",to_str(wpid)],5)
         }
         _=file_remove(wlog)
      } else {
         def str xvfb=_which("xvfb-run")
         if xvfb=="" { files.fail("Neither weston nor xvfb-run available for headless GL") }
         env_assign=env_assign.append("NY_UI_BACKEND=x11")
         gl_renderer="xvfb-llvmpipe"
         mut list xargv=[xvfb,"-a","-s","-screen 0 "+to_str(width)+"x"+to_str(height)+"x24"]
         for a in argv { xargv=xargv.append(a) }
         mut list full_env=env_prefix
         for e in env_assign { full_env=full_env.append(e) }
         result=_run_monitored_work(xargv,full_env,timeout_s,work,monitor)
      }
   } else {
      mut list full_env=env_prefix
      for e in env_assign { full_env=full_env.append(e) }
      result=_run_monitored_work(argv,full_env,timeout_s,work,monitor)
   }
   def int rc=int(result[0])
   def str combined=to_str(result[1])
   def f64 wall_s=float(result[2])
   def int rss_kb=int(result[3])
   def f64 drm_gpu_total_ms=float(result[4])
   _=file_write(log_path,combined)
   mut list frames=[]
   mut list stages=[]
   mut int pool_verts=0,pool_bytes=0
   mut f64 mesh_parse_ms=0.0,materials_ms=0.0,mesh_done_ms=0.0,physics_build_ms=0.0
   mut f64 fast_fps=0.0
   mut int fast_n=0
   mut bool has_fast=false
   mut bool has_fast_avg=false
   mut f64 fast_b=0.0,fast_d=0.0,fast_e=0.0
   for raw_line in str.split(combined,"\n") {
      def str line=str.strip(_strip_ansi(raw_line))
      if line=="" { continue }
      if str.startswith(line,"[studio:frame]") {
         def list fp=_parse_frame_line(line)
         if fp.len==2 {
            def any fp0=fp[0]
            def list vals=fp[1]
            if is_list(vals) && vals.len>=5 { frames=frames.append([int(fp0),vals]) }
         }
         continue
      }
      if str.startswith(line,"[studio:pool]") {
         def list pi=_parse_pool_line(line)
         if pi.len==4 {
            pool_verts=pool_verts+int(pi[1])
            pool_bytes=pool_bytes+int(pi[3])
         }
         continue
      }
      def str st=_parse_stage_line(line)
      if st!="" {
         stages=stages.append(st)
         if str.startswith(st,"mesh.after_parse ") {
            def str mm=_extract_between(st,"ms="," ")
            ;; regex allows ms= value at end too
            if mm=="" {
               def int at=str.find(st,"ms=")
               if at>=0 { mm=str.strip(str._substr(st,at+3,st.len)) }
            }
            if mm!="" && mesh_parse_ms==0.0 { mesh_parse_ms=str.atof(mm) }
         } elif str.startswith(st,"mesh.after_materials ") {
            def int at=str.find(st,"ms=")
            if at>=0 && materials_ms==0.0 { materials_ms=str.atof(str.strip(str._substr(st,at+3,st.len))) }
         } elif str.startswith(st,"mesh.done ") {
            def int at=str.find(st,"total_ms=")
            if at>=0 && mesh_done_ms==0.0 { mesh_done_ms=str.atof(str.strip(str._substr(st,at+9,st.len))) }
         } elif str.startswith(st,"physics ") && str.str_contains(st,"build_ms") {
            def int at=str.find(st,"build_ms")
            if at>=0 { physics_build_ms=physics_build_ms+str.atof(str.strip(str._substr(st,at+8,st.len))) }
         }
         continue
      }
      def list fpl=_parse_fps_line(line)
      if fpl.len==2 && frames.len==0 {
         def f64 ff=float(fpl[0])
         def int frame_n=int(fpl[1])
         if ff>0.0 { fast_fps=ff fast_n=frame_n has_fast=true }
         continue
      }
      def list fal=_parse_fast_avg_line(line)
      if fal.len==3 {
         fast_b=float(fal[0]) fast_d=float(fal[1]) fast_e=float(fal[2]) has_fast_avg=true
      }
   }
   mut int skip=0
   if frames.len>10 {
      skip=_min_int(30,_max_int(4,frames.len/5))
   } elif frames.len>2 { skip=1 }
   mut list kept=[]
   mut int fi=0
   while fi<frames.len {
      if fi>=skip { def any frx=frames[fi]
         kept=kept.append(frx) }
      fi+=1
   }
   mut f64 first_frame_ms=0.0
   if frames.len>0 {
      def any f0=frames[0]
      def list v0=f0[1]
      first_frame_ms=_round(float(v0[0]),3)
   }
   mut int total_frames=frames.len
   if total_frames==0 && has_fast { total_frames=fast_n }
   mut f64 drm_gpu_mean_ms=0.0
   if total_frames>0 && drm_gpu_total_ms>0.0 {
      drm_gpu_mean_ms=_round(drm_gpu_total_ms/float(total_frames),3)
   }
   mut list stage_head=[]
   for s in stages {
      if stage_head.len>=8 { break }
      stage_head=stage_head.append(s)
   }
   mut str renderer=gl_renderer
   if renderer=="" { renderer=(backend=="vk") ? "vulkan-offscreen" : backend }
   mut dict result_obj={
      "name":name,
      "backend":backend,
      "renderer":renderer,
      "resolution":to_str(width)+"x"+to_str(height),
      "rc":rc,
      "wall_s":_round(wall_s,3),
      "total_frames":total_frames,
      "measured_frames":kept.len,
      "rss_kb":rss_kb,
      "drm_gpu_total_ms":_round(drm_gpu_total_ms,2),
      "drm_gpu_mean_ms":drm_gpu_mean_ms,
      "first_frame_ms":first_frame_ms,
      "mesh_parse_ms":_round(mesh_parse_ms,2),
      "materials_ms":_round(materials_ms,2),
      "mesh_done_ms":_round(mesh_done_ms,2),
      "physics_build_ms":_round(physics_build_ms,2),
      "pool_verts":pool_verts,
      "pool_bytes":pool_bytes,
      "stages":stage_head
   }
   if kept.len>0 {
      mut list fms=[],wms=[],ums=[],draws=[],tris=[],cpus=[],gpus=[],upds=[],drws=[],bgns=[],eff_cpus=[]
      for fr in kept {
         def list v=fr[1]
         if v.len>0 { def f64 v0=float(v[0])
            fms=fms.append(v0) }
         if v.len>1 { def f64 v1=float(v[1])
            wms=wms.append(v1) }
         if v.len>2 { def f64 v2=float(v[2])
            ums=ums.append(v2) }
         if v.len>3 { def f64 v3=float(v[3])
            draws=draws.append(v3) }
         if v.len>4 { def f64 v4=float(v[4])
            tris=tris.append(v4) }
         if v.len>5 { def f64 v5=float(v[5])
            cpus=cpus.append(v5) }
         if v.len>6 { def f64 v6=float(v[6])
            gpus=gpus.append(v6) }
         if v.len>7 { def f64 v7=float(v[7])
            upds=upds.append(v7) }
         if v.len>8 { def f64 v8=float(v[8])
            drws=drws.append(v8) }
         if v.len>9 { def f64 v9=float(v[9])
            bgns=bgns.append(v9) }
         if v.len>7 {
            def f64 v7b=float(v[7])
            def f64 v1b=float(v[1])
            def f64 v2b=float(v[2])
            def f64 ev=v7b+v1b+v2b
            eff_cpus=eff_cpus.append(ev)
         }
      }
      fms=sorted(fms) wms=sorted(wms) ums=sorted(ums)
      cpus=sorted(cpus) gpus=sorted(gpus) upds=sorted(upds) drws=sorted(drws) bgns=sorted(bgns)
      eff_cpus=sorted(eff_cpus)
      mut f64 sum_f=0.0
      for x in fms { sum_f=sum_f+float(x) }
      def f64 mean_ms=sum_f/float(fms.len>0 ? fms.len : 1)
      def f64 gpu_p50=gpus.len>0 ? _pct(gpus,0.50) : 0.0
      def f64 gpu_p95=gpus.len>0 ? _pct(gpus,0.95) : 0.0
      mut f64 cpu_p50=cpus.len>0 ? _pct(cpus,0.50) : 0.0
      mut f64 cpu_p95=cpus.len>0 ? _pct(cpus,0.95) : 0.0
      if cpu_p50==0.0 && drws.len>0 {
         cpu_p50=_pct(eff_cpus,0.50)
         cpu_p95=_pct(eff_cpus,0.95)
      }
      mut f64 draws_sum=0.0,tris_sum=0.0
      for x in draws { draws_sum=draws_sum+float(x) }
      for x in tris { tris_sum=tris_sum+float(x) }
      mut int over83=0,over167=0,over33=0
      for x in fms {
         if float(x)>8.33 { over83+=1 }
         if float(x)>16.7 { over167+=1 }
         if float(x)>33.0 { over33+=1 }
      }
      mut f64 fmax=0.0
      for x in fms { if float(x)>fmax { fmax=float(x) } }
      result_obj["fps_mean"]=mean_ms>0.0 ? _round(1000.0/mean_ms,2) : 0.0
      result_obj["frame_mean_ms"]=_round(mean_ms,3)
      result_obj["frame_p50_ms"]=_round(_pct(fms,0.50),3)
      result_obj["frame_p95_ms"]=_round(_pct(fms,0.95),3)
      result_obj["frame_p99_ms"]=_round(_pct(fms,0.99),3)
      result_obj["frame_max_ms"]=_round(fmax,3)
      result_obj["over_8_3ms"]=over83
      result_obj["over_16_7ms"]=over167
      result_obj["over_33ms"]=over33
      result_obj["world_p50_ms"]=_round(_pct(wms,0.50),3)
      result_obj["world_p95_ms"]=_round(_pct(wms,0.95),3)
      result_obj["ui_p50_ms"]=_round(_pct(ums,0.50),3)
      result_obj["ui_p95_ms"]=_round(_pct(ums,0.95),3)
      result_obj["update_p50_ms"]=upds.len>0 ? _round(_pct(upds,0.50),3) : 0.0
      result_obj["update_p95_ms"]=upds.len>0 ? _round(_pct(upds,0.95),3) : 0.0
      result_obj["draw_p50_ms"]=drws.len>0 ? _round(_pct(drws,0.50),3) : 0.0
      result_obj["draw_p95_ms"]=drws.len>0 ? _round(_pct(drws,0.95),3) : 0.0
      result_obj["begin_p50_ms"]=bgns.len>0 ? _round(_pct(bgns,0.50),3) : 0.0
      result_obj["cpu_p50_ms"]=_round(cpu_p50,3)
      result_obj["cpu_p95_ms"]=_round(cpu_p95,3)
      result_obj["gpu_p50_ms"]=_round(gpu_p50,3)
      result_obj["gpu_p95_ms"]=_round(gpu_p95,3)
      result_obj["draws_mean"]=draws.len>0 ? _round(draws_sum/float(draws.len),1) : 0.0
      result_obj["tris_mean"]=tris.len>0 ? _round(tris_sum/float(tris.len),0) : 0.0
   } elif has_fast {
      def f64 mean_ms=1000.0/fast_fps
      result_obj["measured_frames"]=fast_n
      result_obj["fps_mean"]=_round(fast_fps,2)
      result_obj["frame_mean_ms"]=_round(mean_ms,3)
      result_obj["begin_mean_ms"]=has_fast_avg ? _round(fast_b/1000.0,3) : 0.0
      result_obj["draw_mean_ms"]=has_fast_avg ? _round(fast_d/1000.0,3) : 0.0
      result_obj["cpu_mean_ms"]=has_fast_avg ? _round((fast_b+fast_e)/1000.0,3) : 0.0
      result_obj["note"]="parsed from [FPS] avg= (fast-view)"
   } else {
      result_obj["note"]="no [studio:frame] lines emitted"
   }
   result_obj
}

fn _csv_escape(any v) str {
   def str s=to_str(v)
   mut bool need=false
   for i in range(s.len) {
      def int c=load8(s,i)
      if c==44 || c==34 || c==10 || c==13 { need=true break }
   }
   if !need { return s }
   "\""+str.str_replace(s,"\"","\"\"")+"\""
}

fn _write_csv(str path,list fields,list rows) {
   def str nl=chr(10)
   mut str out=str.join(fields,",")+nl
   for row in rows {
      mut list cells=[]
      for f in fields {
         def str k=to_str(f)
         def any v=row.get(k,"")
         cells=cells.append(_csv_escape(v))
      }
      out=out+str.join(cells,",")+nl
   }
   _=file_write(path,out)
}

def list words=files.arguments()
mut str out_arg="",only_arg=""
mut bool rebuild=false,include_audio=false
mut int i=0
while i<words.len {
   def str w=to_str(words[i])
   if w=="--out" || str.startswith(w,"--out=") {
      if w=="--out" { if i+1>=words.len { files.fail("--out needs a value") } out_arg=to_str(words[i+1]) i+=1 }
      else { out_arg=str._substr(w,6,w.len) }
   } elif w=="--only" || str.startswith(w,"--only=") {
      if w=="--only" { if i+1>=words.len { files.fail("--only needs a value") } only_arg=to_str(words[i+1]) i+=1 }
      else { only_arg=str._substr(w,7,w.len) }
   } elif w=="--rebuild" { rebuild=true }
   elif w=="--include-audio" { include_audio=true }
   elif str.startswith(w,"-") { files.fail("unrecognized argument: "+w) }
   else { files.fail("unexpected argument: "+w) }
   i+=1
}

if out_arg=="" { files.fail("usage: perf_desktop.ny --out DIR [--rebuild] [--only NAMES] [--include-audio]") }
def str root=_repo_root()
def str out_dir=ospath.is_abs(out_arg) ? ospath.normalize(out_arg) : ospath.normalize(getcwd()+"/"+out_arg)
files.make_dirs(out_dir)
def str bin_dir=root+"/build/diagnostics/perf-opt/bin"
def str editor_bin=bin_dir+"/editor"
def str compiler=root+"/build/release/ny-full"
_=_ensure_editor(root,compiler,bin_dir,editor_bin,rebuild)
def list scenarios=[
   {"name":"vk_museum_park_idle","backend":"vk","env":["NY_MUSEUM_SCENE=park","NY_UI_STATS=0","NY_UI_TIMEOUT=6"],"args":["--engine","-vk","--headless","--museum-park"],"timeout_s":45},
   {"name":"vk_museum_park_hud","backend":"vk","env":["NY_MUSEUM_SCENE=park","NY_UI_STATS=1","NY_UI_TIMEOUT=6"],"args":["--engine","-vk","--headless","--museum-park"],"timeout_s":45},
   {"name":"vk_museum_lab","backend":"vk","env":["NY_MUSEUM_SCENE=lab","NY_UI_STATS=0","NY_UI_TIMEOUT=6"],"args":["--engine","-vk","--headless","--museum"],"timeout_s":45},
   {"name":"vk_museum_voxel","backend":"vk","env":["NY_MUSEUM_SCENE=quarry","NY_UI_STATS=0","NY_UI_TIMEOUT=6"],"args":["--engine","-vk","--headless","--museum-terrain"],"timeout_s":45},
   {"name":"vk_museum_lab_walk","backend":"vk","env":["NY_MUSEUM_SCENE=lab","NY_UI_STATS=0","NY_UI_TIMEOUT=6"],"args":["--engine","-vk","--headless","--museum","--physics","walk","--physics","play"],"timeout_s":45},
   {"name":"vk_museum_lab_effects","backend":"vk","env":["NY_MUSEUM_SCENE=lab","NY_UI_STATS=0","NY_UI_TIMEOUT=6"],"args":["--engine","-vk","--headless","--museum","--camera","Lab / Effects hall","--physics","play"],"timeout_s":45},
   {"name":"vk_museum_rally_coupe","backend":"vk","env":["NY_MUSEUM_SCENE=lab","NY_UI_STATS=0","NY_UI_TIMEOUT=6","NY_RALLY=1","NY_RALLY_PILOT=1","NY_RALLY_PRESET=1"],"args":["--engine","-vk","--headless","--museum","--physics","walk","--physics","play"],"timeout_s":45},
   {"name":"vk_museum_rally_crawler","backend":"vk","env":["NY_MUSEUM_SCENE=lab","NY_UI_STATS=0","NY_UI_TIMEOUT=6","NY_RALLY=1","NY_RALLY_PILOT=1","NY_RALLY_PRESET=3"],"args":["--engine","-vk","--headless","--museum","--physics","walk","--physics","play"],"timeout_s":45},
   {"name":"vk_museum_motion_sweep","backend":"vk","env":["NY_UI_STATS=0","NY_UI_TIMEOUT=6","NY_GLTF_AUTOPLAY=1"],"args":["--engine","-vk","--headless","--museum-motion","--physics","play"],"timeout_s":45},
   {"name":"gl_museum_lab","backend":"gl","env":["NY_UI_STATS=0","NY_UI_TIMEOUT=16"],"args":["--engine","-gl","load","museum:lab"],"timeout_s":50},
   {"name":"gl_museum_voxel","backend":"gl","env":["NY_UI_STATS=0","NY_UI_TIMEOUT=12"],"args":["--engine","-gl","load","museum:quarry"],"timeout_s":45}
]

if include_audio {
   scenarios=scenarios.append({"name":"vk_museum_park_audio_on","backend":"vk","allow_audio":true,"env":["NY_MUSEUM_SCENE=park","NY_UI_STATS=0","NY_UI_TIMEOUT=6"],"args":["--engine","-vk","--headless","--museum-park"],"timeout_s":45})
}

mut list selected=[]
for part in str.split(only_arg,",") {
   def str k=str.strip(to_str(part))
   if k!="" { selected=selected.append(k) }
}

if selected.len>0 {
   for k in selected {
      mut bool found=false
      for s in scenarios { if to_str(s["name"])==to_str(k) { found=true } }
      if !found { files.fail("unknown desktop scenarios ["+to_str(k)+"]") }
   }
}

def str work=files.scratch(root+"/build")
def str monitor=work+"/monitor.sh"
_monitor_script(monitor)
mut list results=[]
for spec in scenarios {
   def str name=to_str(spec["name"])
   mut bool take=selected.len==0
   for k in selected { if to_str(k)==name { take=true } }
   if !take { continue }
   print("[desktop] running "+name+" ("+to_str(spec.get("backend","vk"))+") ...")
   def dict res=_run_scenario(spec,root,out_dir,editor_bin,work,monitor,include_audio)
   print("  -> rc="+to_str(res.get("rc",0))+" frames="+to_str(res.get("measured_frames",0))+
      " fps="+to_str(res.get("fps_mean",0))+" p50="+to_str(res.get("frame_p50_ms",0))+"ms"+
      " p95="+to_str(res.get("frame_p95_ms",0))+"ms p99="+to_str(res.get("frame_p99_ms",0))+"ms"+
      " cpu="+to_str(res.get("cpu_p50_ms",0))+"ms gpu="+to_str(res.get("gpu_p50_ms",0))+"ms"+
      " drm="+to_str(res.get("drm_gpu_mean_ms",0))+"ms"+
      " draws="+to_str(res.get("draws_mean",0))+" tris="+to_str(res.get("tris_mean",0))+
      " rss="+to_str(res.get("rss_kb",-1))+"KB")
   results=results.append(res)
}

_=file_write(out_dir+"/desktop.json",json.json_encode(results))
def list fields=[
   "name","backend","renderer","resolution","rc","wall_s","total_frames","measured_frames",
   "fps_mean","frame_mean_ms","frame_p50_ms","frame_p95_ms","frame_p99_ms","frame_max_ms",
   "over_8_3ms","over_16_7ms","over_33ms",
   "begin_mean_ms","draw_mean_ms","cpu_mean_ms",
   "world_p50_ms","world_p95_ms","ui_p50_ms","update_p50_ms","draw_p50_ms","begin_p50_ms",
   "cpu_p50_ms","cpu_p95_ms","gpu_p50_ms","gpu_p95_ms","drm_gpu_mean_ms",
   "draws_mean","tris_mean","rss_kb",
   "first_frame_ms","mesh_parse_ms","materials_ms","mesh_done_ms","physics_build_ms",
   "pool_verts","pool_bytes"
]

_write_csv(out_dir+"/desktop.csv",fields,results)
files.tidy()
mut bool good=results.len>0
for r in results {
   if int(r.get("rc",0))!=0 || int(r.get("measured_frames",0))<=0 || float(r.get("frame_p50_ms",0.0))<=0.0 { good=false }
}

if !good { exit(1) }
