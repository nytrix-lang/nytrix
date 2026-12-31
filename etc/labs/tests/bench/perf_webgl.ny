;; Browser WebGL2 benchmark suite for Nytrix using headless Chromium + CDP.
;;
;; Measures real hardware WebGL2 (ANGLE/Vulkan) or --software (SwiftShader):
;; - Optional clean Wasm bundle rebuild via --rebuild (`./make web ...`)
;; - Startup: preloadMs, wasmCompileMs, wasmInstantiateMs, shaderCompileCount,
;;   shaderCompileMs, firstPresentMs, wasmBytes, assetsCount, wasmGrowCount
;; - Per-frame counters and timings summarized in webgl.json / webgl.csv.
;; - Scenarios: idle, walk+camera sweep, heavy effects/movement, F3 HUD, resize burst
;; - Optional isolated import profiling (--profile-imports).
use core
use core.str as str
use core.math as math
use core.math.parse.data.json as json
use core.os (args,getcwd,file_read,file_write,file_exists,is_file,is_dir,monotonic_ns,msleep,file_remove)
use core.os.path as ospath
use core.os.fs as fs
use core.comp.tools.project.files as files
use "./web_cdp.ny" as web

fn _repo_root() str {
   mut str p=to_str(args()[0])
   if !ospath.is_abs(p) { p=getcwd()+"/"+p }
   mut str r=ospath.dirname(p)
   for i in range(4) { r=ospath.dirname(r) }
   r
}

fn _round(f64 v,int digits) f64 {
   mut f64 scale=1.0
   for i in range(digits) { scale=scale*10.0 }
   float(math.round(v*scale))/scale
}

fn _min_int(int a,int b) int { a<b ? a : b }

fn _max_int(int a,int b) int { a>b ? a : b }

fn _pct(list vals, f64 p) f64 {
   if vals.len==0 { return 0.0 }
   mut list s=[]
   for v in vals { s=s.append(float(v)) }
   s=sorted(s)
   mut int idx=int(p*float(s.len))
   if idx>s.len-1 { idx=s.len-1 }
   if idx<0 { idx=0 }
   float(s[idx])
}

fn _sum(list vals) f64 {
   mut f64 t=0.0
   for v in vals { t=t+float(v) }
   t
}

fn _col(list frames,str key) list {
   mut list out=[]
   for f in frames {
      if is_dict(f) { out=out.append(float(f.get(key,0))) }
      else { out=out.append(0.0) }
   }
   out
}

fn _summarize(list frames) dict {
   if frames.len==0 { return {"measured_frames":0} }
   def list cpu=_col(frames,"cpuMs")
   mut list raf_all=_col(frames,"rafMs")
   mut list raf=[]
   for x in raf_all { if float(x)>0.0 { raf=raf.append(x) } }
   def list dp=_col(frames,"drawPassMs")
   def list sp=_col(frames,"shadowPassMs")
   def list pr=_col(frames,"presentMs")
   def int n=frames.len
   def f64 mean_cpu=_sum(cpu)/float(n)
   def f64 mean_raf=raf.len>0 ? _sum(raf)/float(raf.len) : 0.0
   def dict f0=frames[0]
   def dict f1=frames[n-1]
   def f64 heap0=float(f0.get("wasmHeapBytes",0))
   def f64 heap1=float(f1.get("wasmHeapBytes",0))
   def int grow0=int(f0.get("wasmGrowCount",0))
   def int grow1=int(f1.get("wasmGrowCount",0))
   def f64 heap_delta=heap1>heap0 ? heap1-heap0 : 0.0
   mut f64 cpu_max=0.0
   mut int over167=0,over33=0
   for x in cpu {
      def f64 xf=float(x)
      if xf>cpu_max { cpu_max=xf }
      if xf>16.7 { over167+=1 }
      if xf>33.0 { over33+=1 }
   }
   def list draws=_col(frames,"draws")
   def list inst=_col(frames,"instancedDraws")
   def list tris=_col(frames,"triangles")
   def list cmds=_col(frames,"commands")
   def list psw=_col(frames,"programSwitches")
   def list vao=_col(frames,"vaoBinds")
   def list texb=_col(frames,"textureBinds")
   def list uni=_col(frames,"uniformCalls")
   def list bups=_col(frames,"bufferUploads")
   def list bub=_col(frames,"bufferUploadBytes")
   def list tups=_col(frames,"texUploads")
   def list tub=_col(frames,"texUploadBytes")
   def list ssh=_col(frames,"staticShadowHit")
   def list dsc=_col(frames,"dynShadowCasters")
   def f64 fn_count=float(n)
   mut dict out={}
   out["measured_frames"]=n
   out["fps_est_cpu"]=mean_cpu>0.0 ? _round(1000.0/mean_cpu,2) : 0.0
   out["fps_raf"]=mean_raf>0.0 ? _round(1000.0/mean_raf,2) : 0.0
   out["cpu_mean_ms"]=_round(mean_cpu,3)
   out["cpu_p50_ms"]=_round(_pct(cpu,0.50),3)
   out["cpu_p95_ms"]=_round(_pct(cpu,0.95),3)
   out["cpu_p99_ms"]=_round(_pct(cpu,0.99),3)
   out["cpu_max_ms"]=_round(cpu_max,3)
   out["over_16_7ms"]=over167
   out["over_33ms"]=over33
   out["raf_mean_ms"]=_round(mean_raf,3)
   out["raf_p50_ms"]=raf.len>0 ? _round(_pct(raf,0.50),3) : 0.0
   out["raf_p95_ms"]=raf.len>0 ? _round(_pct(raf,0.95),3) : 0.0
   out["raf_p99_ms"]=raf.len>0 ? _round(_pct(raf,0.99),3) : 0.0
   out["draw_pass_p50_ms"]=_round(_pct(dp,0.50),3)
   out["shadow_pass_p50_ms"]=_round(_pct(sp,0.50),3)
   out["present_p50_ms"]=_round(_pct(pr,0.50),3)
   out["draws_mean"]=_round(_sum(draws)/fn_count,1)
   out["instanced_draws_mean"]=_round(_sum(inst)/fn_count,1)
   out["tris_mean"]=_round(_sum(tris)/fn_count,0)
   out["commands_mean"]=_round(_sum(cmds)/fn_count,1)
   out["program_switches_mean"]=_round(_sum(psw)/fn_count,1)
   out["vao_binds_mean"]=_round(_sum(vao)/fn_count,1)
   out["texture_binds_mean"]=_round(_sum(texb)/fn_count,1)
   out["uniform_calls_mean"]=_round(_sum(uni)/fn_count,1)
   out["buffer_uploads_mean"]=_round(_sum(bups)/fn_count,1)
   out["buffer_upload_kb_mean"]=_round(_sum(bub)/fn_count/1024.0,2)
   out["tex_uploads_mean"]=_round(_sum(tups)/fn_count,2)
   out["tex_upload_kb_mean"]=_round(_sum(tub)/fn_count/1024.0,2)
   out["static_shadow_hit_pct"]=_round(100.0*_sum(ssh)/fn_count,1)
   out["dyn_shadow_casters_mean"]=_round(_sum(dsc)/fn_count,1)
   out["wasm_heap_mb"]=_round(heap1/(1024.0*1024.0),2)
   out["wasm_heap_delta_mb"]=_round(heap_delta/(1024.0*1024.0),2)
   out["wasm_heap_kb_per_frame"]=_round(heap_delta/float(n>1 ? n : 1)/1024.0,2)
   out["wasm_grow_count"]=grow1
   out["wasm_grow_delta"]=grow1>grow0 ? grow1-grow0 : 0
   out["js_heap_mb"]=_round(float(f1.get("jsHeapBytes",0))/(1024.0*1024.0),2)
   out
}

@effects(all)
fn _wait_frames(dict cdp,int count,f64 timeout_s,int poll_ms=100) dict {
   def int deadline=monotonic_ns()+int(timeout_s*1000000000.0)
   mut int last_n=0
   while monotonic_ns()<deadline {
      def dict r=web.cdp_eval_json(cdp,"(window.__nyPerf && window.__nyPerf.frames.length) || 0",false)
      cdp=r.get("cdp",cdp)
      mut int n=0
      if bool(r.get("ok",false)) {
         def any v=r.get("value",0)
         if is_int(v) || is_float(v) { n=int(v) }
      }
      last_n=n
      if last_n>=count { return {"ok":true,"cdp":cdp,"count":last_n} }
      _=web.cdp_sleep_ms(poll_ms)
   }
   {"ok":false,"cdp":cdp,"count":last_n,"error":"WebGL collected "+to_str(last_n)+"/"+to_str(count)+" frames in "+str.to_fixed(timeout_s,1)+"s"}
}

@effects(all)
fn _wait_first_present(dict cdp,f64 timeout_s) dict {
   def int deadline=monotonic_ns()+int(timeout_s*1000000000.0)
   while monotonic_ns()<deadline {
      def dict r=web.cdp_eval_json(cdp,"window.__nyPerf ? window.__nyPerf.startup.firstPresentMs : 0",false)
      cdp=r.get("cdp",cdp)
      if bool(r.get("ok",false)) {
         def any v=r.get("value",0)
         if is_float(v) || is_int(v) {
            def f64 fv=float(v)
            if fv>0.0 { return {"ok":true,"cdp":cdp,"value":fv} }
         }
      }
      _=web.cdp_sleep_ms(150)
   }
   {"ok":false,"cdp":cdp,"error":"WebGL never presented a frame"}
}

@effects(all)
fn _navigate(dict cdp,str url) dict {
   def int t0=monotonic_ns()
   cdp=web.cdp_call(cdp,"Page.navigate",{"url":url}).get("cdp",cdp)
   def dict w=web.cdp_wait_for(cdp,"document.readyState === 'complete'",30000,20)
   cdp=w.get("cdp",cdp)
   {"ok":bool(w.get("ok",false)),"cdp":cdp,"t0":t0}
}

@effects(all)
fn _reset(dict cdp) dict {
   web.cdp_eval(cdp,"() => window.__nyPerf && window.__nyPerf.reset()",false).get("cdp",cdp)
}

@effects(all)
fn _get_frames(dict cdp) dict {
   def dict r=web.cdp_eval_json(cdp,"window.__nyPerf ? window.__nyPerf.frames : []",false)
   def any v=r.get("value",[])
   if !is_list(v) { v=[] }
   {"ok":bool(r.get("ok",false)),"cdp":r.get("cdp",cdp),"frames":v}
}

fn _scenario_name(list frames,str name,str renderer) dict {
   def dict s=_summarize(frames)
   mut dict out={"name":name,"renderer":renderer}
   for k in s.keys() { out[k]=s[k] }
   out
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

fn _write_csv(str path,list rows) {
   if rows.len==0 { return }
   def str nl=chr(10)
   def dict first=rows[0]
   mut list fields=[]
   for k in first.keys() { fields=fields.append(to_str(k)) }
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
mut str app_arg="",out_arg="",source="core/os/render/viewer/play/museum/game.ny"
mut bool rebuild=false,software=false,profile_imports=false
mut int frames_n=120,profile_frames=35
mut int i=0
while i<words.len {
   def str w=to_str(words[i])
   if w=="--app-dir" || str.startswith(w,"--app-dir=") {
      if w=="--app-dir" { if i+1>=words.len { files.fail("--app-dir needs a value") } app_arg=to_str(words[i+1]) i+=1 }
      else { app_arg=str._substr(w,10,w.len) }
   } elif w=="--out" || str.startswith(w,"--out=") {
      if w=="--out" { if i+1>=words.len { files.fail("--out needs a value") } out_arg=to_str(words[i+1]) i+=1 }
      else { out_arg=str._substr(w,6,w.len) }
   } elif w=="--rebuild" { rebuild=true }
   elif w=="--source" || str.startswith(w,"--source=") {
      if w=="--source" { if i+1>=words.len { files.fail("--source needs a value") } source=to_str(words[i+1]) i+=1 }
      else { source=str._substr(w,8,w.len) }
   } elif w=="--software" { software=true }
   elif w=="--frames" || str.startswith(w,"--frames=") {
      if w=="--frames" { if i+1>=words.len { files.fail("--frames needs a value") } frames_n=atoi(to_str(words[i+1])) i+=1 }
      else { frames_n=atoi(str._substr(w,9,w.len)) }
   } elif w=="--profile-imports" { profile_imports=true }
   elif w=="--profile-frames" || str.startswith(w,"--profile-frames=") {
      if w=="--profile-frames" { if i+1>=words.len { files.fail("--profile-frames needs a value") } profile_frames=atoi(to_str(words[i+1])) i+=1 }
      else { profile_frames=atoi(str._substr(w,16,w.len)) }
   } elif str.startswith(w,"-") { files.fail("unrecognized argument: "+w) }
   else { files.fail("unexpected argument: "+w) }
   i+=1
}

if out_arg=="" { files.fail("usage: perf_webgl.ny --out DIR [--app-dir DIR] [--rebuild] [--software] [--frames N] [--profile-imports]") }
if frames_n<1 || frames_n>2000 || profile_frames<1 || profile_frames>2000 { files.fail("frame counts must fit the 2000-frame browser history") }
def str root=_repo_root()
def str final_web=root+"/build/diagnostics/perf-opt/web-museum-final"
def str fallback_web=root+"/build/web/museum"

if app_arg=="" { app_arg=file_exists(final_web) ? final_web : fallback_web }
def str app_dir=ospath.is_abs(app_arg) ? ospath.normalize(app_arg) : ospath.normalize(getcwd()+"/"+app_arg)
def str out_dir=ospath.is_abs(out_arg) ? ospath.normalize(out_arg) : ospath.normalize(getcwd()+"/"+out_arg)
files.make_dirs(out_dir)
mut f64 rebuild_s=0.0

if rebuild {
   def list cmd=[root+"/make","web",source,"--out",app_dir,"--assets","etc/assets/models","--assets","etc/assets/themes","--assets","etc/assets/fonts","--preload-all"]
   print("[webgl] rebuilding bundle: "+str.join(cmd," "))
   def int t0=monotonic_ns()
   def list runcmd=["/usr/bin/env","NY_AUDIO_BACKEND=none","PULSE_SERVER=no-audio"]
   for a in cmd { runcmd=runcmd.append(a) }
   def dict r=files.run(runcmd,600)
   rebuild_s=_round(float(monotonic_ns()-t0)/1000000000.0,2)
   if int(r.get("code",1))!=0 {
      def str said=to_str(r.get("stdout",""))
      def int cut=said.len>4000 ? said.len-4000 : 0
      eprint(str._substr(said,cut,said.len))
      files.fail("web bundle rebuild failed ("+to_str(r.get("code",1))+" ) in "+str.to_fixed(rebuild_s,1)+"s")
   }
   print("[webgl] rebuilt "+app_dir+" in "+str.to_fixed(rebuild_s,1)+"s")
}

if !file_exists(app_dir+"/index.html") {
   eprint("missing "+app_dir+"/index.html")
   exit(1)
}

def dict server=web.http_start(app_dir)

if !bool(server.get("ok",false)) { files.fail("cannot start static server") }
def int port=int(server.get("port",0))
def str base_url="http://127.0.0.1:"+to_str(port)+"/index.html?bench=1"
def str prof_url=base_url+"&profileImports=1"
mut list launch_args=[
   "--no-sandbox","--enable-webgl","--ignore-gpu-blocklist","--enable-unsafe-swiftshader","--mute-audio"
]

if software {
   launch_args=launch_args.append("--use-gl=angle")
   launch_args=launch_args.append("--use-angle=swiftshader")
} else {
   launch_args=launch_args.append("--use-gl=angle")
   launch_args=launch_args.append("--use-angle=vulkan")
   launch_args=launch_args.append("--enable-features=Vulkan")
}

def str browser=file_exists("/usr/bin/chromium") ? "/usr/bin/chromium" : "chromium"
def dict cdp0=web.cdp_launch(browser,launch_args,1280,720)

if !bool(cdp0.get("ok",false)) {
   _=web.http_stop(server)
   files.fail("failed to launch browser: "+to_str(cdp0.get("error","")))
}

mut dict cdp=web.cdp_set_viewport(cdp0,1280,720,1,false)
mut list results=[]
mut dict startup={}
mut str renderer="unknown"
mut list top_imports=[]
mut list console_errors=[]
def dict nav=_navigate(cdp,base_url)
cdp=nav.get("cdp",cdp)

if !bool(nav.get("ok",false)) { console_errors=console_errors.append("pageerror: navigation failed") }
def dict wf=_wait_first_present(cdp,60.0)
cdp=wf.get("cdp",cdp)

if !bool(wf.get("ok",false)) { console_errors=console_errors.append("pageerror: "+to_str(wf.get("error",""))) }
def dict wfr=_wait_frames(cdp,25,45.0)
cdp=wfr.get("cdp",cdp)

if !bool(wfr.get("ok",false)) { console_errors=console_errors.append("pageerror: "+to_str(wfr.get("error",""))) }
def dict sr=web.cdp_eval_json(cdp,"window.__nyPerf ? window.__nyPerf.startup : {}",false)
cdp=sr.get("cdp",cdp)

if is_dict(sr.get("value",{})) { startup=sr.get("value",{}) }
def str renderer_expr="""() => {
  const c = document.getElementById('glCanvas');
  if (!c) return 'no-canvas';
  const gl = c.getContext('webgl2');
  if (!gl) return 'no-webgl2';
  const e = gl.getExtension('WEBGL_debug_renderer_info');
  return e ? gl.getParameter(e.UNMASKED_RENDERER_WEBGL) : gl.getParameter(gl.RENDERER);
}"""
def dict rr=web.cdp_eval(cdp,"("+renderer_expr+")()",false)
cdp=rr.get("cdp",cdp)
renderer=to_str(rr.get("value","unknown"))
print("[webgl] renderer="+renderer+" startup="+json.json_encode(startup))

;; Scenario 1: idle
cdp=_reset(cdp)
def dict w1=_wait_frames(cdp,frames_n,45.0)
cdp=w1.get("cdp",cdp)

if !bool(w1.get("ok",false)) { console_errors=console_errors.append("pageerror: "+to_str(w1.get("error",""))) }
def dict gf1=_get_frames(cdp)
cdp=gf1.get("cdp",cdp)
def dict idle=_scenario_name(gf1.get("frames",[]),"webgl_museum_idle",renderer)
results=results.append(idle)
def dict ss1=web.cdp_screenshot(cdp,out_dir+"/webgl_idle.png")
cdp=ss1.get("cdp",cdp)
print("  [idle]    fps="+to_str(idle.get("fps_est_cpu",0))+" p50="+to_str(idle.get("cpu_p50_ms",0))+"ms p95="+to_str(idle.get("cpu_p95_ms",0))+"ms draws="+to_str(idle.get("draws_mean",0))+" upKB="+to_str(idle.get("buffer_upload_kb_mean",0))+" shHit="+to_str(idle.get("static_shadow_hit_pct",0))+"% heap="+to_str(idle.get("wasm_heap_mb",0))+"MB(+"+to_str(idle.get("wasm_heap_kb_per_frame",0))+"KB/f)")

;; Scenario 2: walk + mouse camera sweep
cdp=_reset(cdp)
cdp=web.cdp_key_down(cdp,"KeyW")
for step in range(8) {
   cdp=web.cdp_mouse_move(cdp,640+(step-4)*45,360)
   _=web.cdp_sleep_ms(140)
}

cdp=web.cdp_key_up(cdp,"KeyW")
def dict w2=_wait_frames(cdp,_max_int(30,frames_n/2),35.0)
cdp=w2.get("cdp",cdp)

if !bool(w2.get("ok",false)) { console_errors=console_errors.append("pageerror: "+to_str(w2.get("error",""))) }
def dict gf2=_get_frames(cdp)
cdp=gf2.get("cdp",cdp)
def dict walk=_scenario_name(gf2.get("frames",[]),"webgl_museum_walk_sweep",renderer)
results=results.append(walk)
def dict ss2=web.cdp_screenshot(cdp,out_dir+"/webgl_walk.png")
cdp=ss2.get("cdp",cdp)
print("  [walk]    fps="+to_str(walk.get("fps_est_cpu",0))+" p50="+to_str(walk.get("cpu_p50_ms",0))+"ms p95="+to_str(walk.get("cpu_p95_ms",0))+"ms draws="+to_str(walk.get("draws_mean",0))+" upKB="+to_str(walk.get("buffer_upload_kb_mean",0))+" shHit="+to_str(walk.get("static_shadow_hit_pct",0))+"%")

;; Scenario 3: heavy movement/effects/dynamic shadow activity
cdp=_reset(cdp)
cdp=web.cdp_key_down(cdp,"ShiftLeft")
cdp=web.cdp_key_down(cdp,"KeyW")
cdp=web.cdp_key_down(cdp,"KeyD")
for step in range(6) {
   if step%2==0 { cdp=web.cdp_key_press(cdp,"Space") }
   cdp=web.cdp_mouse_move(cdp,640+(step-3)*60,340+(step%3)*20)
   _=web.cdp_sleep_ms(160)
}

cdp=web.cdp_key_up(cdp,"KeyD")
cdp=web.cdp_key_up(cdp,"KeyW")
cdp=web.cdp_key_up(cdp,"ShiftLeft")
def dict w3=_wait_frames(cdp,_max_int(30,frames_n/2),35.0)
cdp=w3.get("cdp",cdp)

if !bool(w3.get("ok",false)) { console_errors=console_errors.append("pageerror: "+to_str(w3.get("error",""))) }
def dict gf3=_get_frames(cdp)
cdp=gf3.get("cdp",cdp)
def dict fx=_scenario_name(gf3.get("frames",[]),"webgl_museum_heavy_effects",renderer)
results=results.append(fx)
def dict ss3=web.cdp_screenshot(cdp,out_dir+"/webgl_effects.png")
cdp=ss3.get("cdp",cdp)
print("  [effects] fps="+to_str(fx.get("fps_est_cpu",0))+" p50="+to_str(fx.get("cpu_p50_ms",0))+"ms p95="+to_str(fx.get("cpu_p95_ms",0))+"ms draws="+to_str(fx.get("draws_mean",0))+" upKB="+to_str(fx.get("buffer_upload_kb_mean",0))+" shHit="+to_str(fx.get("static_shadow_hit_pct",0))+"%")

;; Scenario 4: F3 HUD open
cdp=_reset(cdp)
cdp=web.cdp_key_press(cdp,"F3")
def dict w4=_wait_frames(cdp,_max_int(30,frames_n/2),35.0)
cdp=w4.get("cdp",cdp)

if !bool(w4.get("ok",false)) { console_errors=console_errors.append("pageerror: "+to_str(w4.get("error",""))) }
def dict gf4=_get_frames(cdp)
cdp=gf4.get("cdp",cdp)
def dict hud=_scenario_name(gf4.get("frames",[]),"webgl_museum_hud_f3",renderer)
results=results.append(hud)
def dict ss4=web.cdp_screenshot(cdp,out_dir+"/webgl_hud.png")
cdp=ss4.get("cdp",cdp)
cdp=web.cdp_key_press(cdp,"F3")
print("  [hud]     fps="+to_str(hud.get("fps_est_cpu",0))+" p50="+to_str(hud.get("cpu_p50_ms",0))+"ms p95="+to_str(hud.get("cpu_p95_ms",0))+"ms draws="+to_str(hud.get("draws_mean",0))+" upKB="+to_str(hud.get("buffer_upload_kb_mean",0)))

;; Scenario 5: canvas resize burst
cdp=_reset(cdp)
for dim in [[1600,900],[960,540],[1440,810],[1280,720]] {
   def int vw=int(dim[0]),vh=int(dim[1])
   cdp=web.cdp_set_viewport(cdp,vw,vh,1,false)
   _=web.cdp_sleep_ms(350)
}

def dict w5=_wait_frames(cdp,20,30.0)
cdp=w5.get("cdp",cdp)

if !bool(w5.get("ok",false)) { console_errors=console_errors.append("pageerror: "+to_str(w5.get("error",""))) }
def dict gf5=_get_frames(cdp)
cdp=gf5.get("cdp",cdp)
def dict rsz=_scenario_name(gf5.get("frames",[]),"webgl_museum_resize",renderer)
results=results.append(rsz)
print("  [resize]  fps="+to_str(rsz.get("fps_est_cpu",0))+" p50="+to_str(rsz.get("cpu_p50_ms",0))+"ms p95="+to_str(rsz.get("cpu_p95_ms",0))+"ms draws="+to_str(rsz.get("draws_mean",0))+" texKB="+to_str(rsz.get("tex_upload_kb_mean",0)))

;; Collect errors recorded by the shared CDP helper.
for e in web.cdp_errors(cdp) { console_errors=console_errors.append(to_str(e)) }
_=web.cdp_close(cdp)

;; Optional isolated import profiling pass in a fresh browser.
if profile_imports {
   print("[webgl] running isolated import-profile pass ("+to_str(profile_frames)+" frames) ...")
   def dict pcdp0=web.cdp_launch(browser,launch_args,1280,720)
   if bool(pcdp0.get("ok",false)) {
      mut dict pcdp=web.cdp_set_viewport(pcdp0,1280,720,1,false)
      def dict pn=_navigate(pcdp,prof_url)
      pcdp=pn.get("cdp",pcdp)
      def dict pwf=_wait_first_present(pcdp,60.0)
      pcdp=pwf.get("cdp",pcdp)
      def dict pwf12=_wait_frames(pcdp,12,35.0)
      pcdp=pwf12.get("cdp",pcdp)
      pcdp=_reset(pcdp)
      def dict pwin=_wait_frames(pcdp,profile_frames,35.0)
      pcdp=pwin.get("cdp",pcdp)
      def dict imp_r=web.cdp_eval_json(pcdp,"window.__nyPerf ? window.__nyPerf.imports : {}",false)
      pcdp=imp_r.get("cdp",pcdp)
      def dict imp=imp_r.get("value",{})
      def dict pn_r=web.cdp_eval_json(pcdp,"(window.__nyPerf && window.__nyPerf.frames.length) || 0",false)
      pcdp=pn_r.get("cdp",pcdp)
      def int prof_n=int(pn_r.get("value",0))
      mut list rows=[]
      if is_dict(imp) {
         for k in imp.keys() {
            def any v=imp[k]
            if is_dict(v) {
               def str kk=to_str(k)
               def int calls=int(v.get("calls",0))
               def f64 ms=float(v.get("ms",0.0))
               def int denom=prof_n>0 ? prof_n : 1
               rows=rows.append({"name":kk,"calls":calls,"calls_per_frame":_round(float(calls)/float(denom),1),"ms":_round(ms,3),"ms_per_frame":_round(ms/float(denom),3)})
            }
         }
      }
      ;; sort desc by ms
      mut int a=0
      while a<rows.len {
         mut int b=a+1
         while b<rows.len {
            if float(rows[b]["ms"])>float(rows[a]["ms"]) { def any tmp=rows[a] rows[a]=rows[b] rows[b]=tmp }
            b+=1
         }
         a+=1
      }
      mut int take=0
      for row in rows {
         if take>=40 { break }
         top_imports=top_imports.append(row)
         take+=1
      }
      for e in web.cdp_errors(pcdp) { console_errors=console_errors.append(to_str(e)) }
      _=web.cdp_close(pcdp)
      if top_imports.len>0 {
         print("  [imports] profiled "+to_str(prof_n)+" frames; top: "+to_str(top_imports[0]["name"])+" ("+to_str(top_imports[0]["calls_per_frame"])+"/f, "+to_str(top_imports[0]["ms_per_frame"])+"ms/f)")
      }
   }
}

_=web.http_stop(server)
mut list ce=[]
for e in console_errors {
   if ce.len>=20 { break }
   ce=ce.append(e)
}

def dict payload={
   "app_dir":app_dir,
   "rebuild_s":rebuild_s,
   "software":software,
   "renderer":renderer,
   "startup":startup,
   "scenarios":results,
   "top_imports":top_imports,
   "console_errors":ce
}

_=file_write(out_dir+"/webgl.json",json.json_encode(payload))
_write_csv(out_dir+"/webgl.csv",results)

if console_errors.len>0 || results.len==0 { exit(1) }
