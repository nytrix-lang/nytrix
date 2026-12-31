;; Play a packaged `./make web` app in headless software Chromium.
;;
;; Usage: play.ny DIR [--keys W,S] [--seconds N] [--shot OUT.png] [--json OUT.json]
;;
;; Checks that the page reports SwiftShader (never a hardware GPU), the game
;; keeps presenting frames, the canvas is not blank, and held keys change the
;; picture. Prints cold load, frame-time and memory numbers (software
;; rendering: compare runs, not absolute speed). Audio is muted.
use core
use core.str as str
use core.math as math
use core.math.parse.data.json as json
use core.os (file_read,file_write,file_exists,is_file,list_dir,monotonic_ns,msleep,getcwd)
use core.os.path as ospath
use core.comp.tools.project.files as files
use "../../../../bench/web_cdp.ny" as web

ARGS = ["--use-gl=angle", "--use-angle=swiftshader",
   "--enable-unsafe-swiftshader", "--disable-gpu-compositing",
   "--mute-audio", "--no-proxy-server", "--disable-background-networking"]

;; Reads the presented framebuffer (preserveDrawingBuffer is on) and reduces
;; it to a coarse signature: non-black fraction, distinct colours, and a
;; 16x9 grid of luma sums that moves when the game state changes.
def str SAMPLE = """() => {
  const c = document.getElementById('glCanvas');
  const gl = c.getContext('webgl2');
  const w = gl.drawingBufferWidth, h = gl.drawingBufferHeight;
  const px = new Uint8Array(w * h * 4);
  gl.readPixels(0, 0, w, h, gl.RGBA, gl.UNSIGNED_BYTE, px);
  let lit = 0; const colours = new Set(); const grid = new Array(144).fill(0);
  for (let y = 0; y < h; y += 2) for (let x = 0; x < w; x += 2) {
    const i = (y * w + x) * 4, l = px[i] + px[i + 1] + px[i + 2];
    if (l > 24) lit++;
    if (colours.size < 4096) colours.add((px[i] << 16) | (px[i + 1] << 8) | px[i + 2]);
    grid[Math.min(8, (y * 9 / h) | 0) * 16 + Math.min(15, (x * 16 / w) | 0)] += l;
  }
  return {w, h, lit: lit / ((w >> 1) * (h >> 1)), colours: colours.size, grid,
          presented: Number(c.dataset.presented || 0)};
}"""

;; Input latency: dispatch a keydown in the page, then count the time until
;; a presented frame's signature differs from the frame before the press.
def str LATENCY = """(code) => new Promise(done => {
  const c = document.getElementById('glCanvas');
  const sig = () => { const gl = c.getContext('webgl2'); const w = gl.drawingBufferWidth, h = gl.drawingBufferHeight;
    const px = new Uint8Array(w * h * 4); gl.readPixels(0, 0, w, h, gl.RGBA, gl.UNSIGNED_BYTE, px);
    let s = 0; for (let i = 0; i < px.length; i += 40) s = (s * 31 + px[i]) | 0; return s; };
  requestAnimationFrame(() => {
    const before = sig(), n0 = Number(c.dataset.presented || 0), t0 = performance.now();
    window.dispatchEvent(new KeyboardEvent('keydown', {code, key: code}));
    (function poll() {
      const n = Number(c.dataset.presented || 0);
      if (n !== n0 && sig() !== before) {
        window.dispatchEvent(new KeyboardEvent('keyup', {code, key: code}));
        return done({ms: performance.now() - t0, frames: n - n0});
      }
      if (performance.now() - t0 > 2000) return done({ms: -1, frames: n - n0});
      requestAnimationFrame(poll);
    })();
  });
})"""

;; Static renderer fixture. Test actual presentation, including pixels on both
;; sides of the depth pass. Draw counters alone cannot catch an opaque overlay.
def str RENDER_PIXELS = """() => {
  const g = document.getElementById("glCanvas").getContext("webgl2");
  const w = g.drawingBufferWidth, h = g.drawingBufferHeight;
  const px = new Uint8Array(w*h*4);
  g.readPixels(0,0,w,h,g.RGBA,g.UNSIGNED_BYTE,px);
  const at = (x,y) => 4*(Math.floor(x)+w*(h-1-Math.floor(y)));
  const white = (x,y) => px.slice(at(x,y),at(x,y)+3).every(c => c>244);
  const gates = [new Set(),new Set()];
  let blue=0;
  for(let y=0;y<h;y+=2) for(let x=0;x<w;x+=2) {
    const i=at(x,y), r=px[i], b=px[i+2];
    if(Math.abs(x-w/2)<h*0.19) {
      if(b>r+40 && b>80) blue++;
    } else {
      const colors=gates[Number(x>w/2)];
      if(colors.size<2048) colors.add((r<<16)|(px[i+1]<<8)|b);
    }
  }
  const receiver = dx => px[at(w/2+dx*h,h*0.69)];
  return {center:white(w/2,h/2), before:white(5,17), after:white(5,5),
          sunlit:receiver(-0.09), shadow:receiver(0.09),
          blue, gates:gates.map(set=>set.size), error:g.getError()};
}"""
def str RENDERER = """() => {
  const gl = document.createElement('canvas').getContext('webgl2');
  if (!gl) return 'none';
  const e = gl.getExtension('WEBGL_debug_renderer_info');
  return e ? gl.getParameter(e.UNMASKED_RENDERER_WEBGL) : gl.getParameter(gl.RENDERER);
}"""
def str FRAMES = """(ms) => new Promise(done => {
  const c = document.getElementById('glCanvas'), out = [];
  let last = Number(c.dataset.presented || 0), t0 = performance.now(), prev = t0;
  function tick(t) {
    const n = Number(c.dataset.presented || 0);
    if (n !== last) { out.push(t - prev); prev = t; last = n; }
    if (t - t0 < ms) requestAnimationFrame(tick); else done(out);
  }
  requestAnimationFrame(tick);
})"""

fn _fail(str why) {
   eprint("error: " + why)
   files.tidy()
   exit(2)
}

fn _round(f64 v, int digits) f64 {
   mut f64 scale=1.0
   for i in range(digits) { scale=scale*10.0 }
   def int total=math.round(v*scale)
   float(total)/scale
}

fn _pad_left(str s, int width) str {
   mut str out=s
   while out.len<width { out=" "+out }
   out
}

fn _parse_f64(str s, str name) f64 {
   mut int i=0
   mut bool seen=false
   while i<s.len {
      def c=load8(s,i)
      if (c>=48 && c<=57) || c==46 || c==45 || c==43 || c==101 || c==69 { seen=true }
      else { _fail("invalid "+name+": "+s) }
      i+=1
   }
   if !seen { _fail("invalid "+name+": "+s) }
   str.atof(s)
}

fn _parse_int(str s, str name) int {
   mut bool digit=false
   mut int i=0
   while i<s.len && !digit {
      def c=load8(s,i)
      if c>=48 && c<=57 { digit=true }
      i+=1
   }
   if !digit { _fail("invalid "+name+": "+s) }
   atoi(s)
}

fn _diff(dict a, dict b) f64 {
   def list ga=a.get("grid",[]),gb=b.get("grid",[])
   mut f64 total=0.0
   mut int i=0
   while i<ga.len && i<gb.len {
      total=total+math.abs(float(ga[i])-float(gb[i]))
      i+=1
   }
   mut f64 denom=0.0
   for x in ga { denom=denom+float(x) }
   total/(denom>1.0 ? denom : 1.0)
}

fn _pct(list values, f64 q) f64 {
   if values.len==0 { return 0.0 }
   mut list s=[]
   for v in values { s=s.append(float(v)) }
   s=sorted(s)
   mut int idx=int(q*float(s.len))
   if idx>s.len-1 { idx=s.len-1 }
   if idx<0 { idx=0 }
   float(s[idx])
}

fn _profile_report(dict profile) {
   def list nodes=profile.get("nodes",[])
   def dict by_id={}
   mut dict parent={}
   for n in nodes {
      if !is_dict(n) { continue }
      def int nid=int(n.get("id",0))
      by_id[nid]=n
      def list children=n.get("children",[])
      for ch in children { parent[int(ch)]=nid }
   }
   def list samples=profile.get("samples",[])
   def list deltas=profile.get("timeDeltas",[])
   mut dict self_t={}
   mut dict total_t={}
   mut int i=0
   while i<samples.len && i<deltas.len {
      def int sid=int(samples[i])
      def int dt=int(deltas[i])
      def dict node=by_id.get(sid,{})
      def dict cf=node.get("callFrame",{})
      def str fname=to_str(cf.get("functionName",""))
      if fname=="" { fname="(anon)" }
      self_t[fname]=int(self_t.get(fname,0))+dt
      mut dict seen={}
      mut int cur=sid
      while cur!=-1 && by_id.contains(cur) {
         def dict cn=by_id.get(cur,{})
         def dict ccf=cn.get("callFrame",{})
         def str name=to_str(ccf.get("functionName",""))
         if name=="" { name="(anon)" }
         if !seen.contains(name) {
            seen.set(name,true)
            total_t[name]=int(total_t.get(name,0))+dt
         }
         if parent.contains(cur) { cur=int(parent.get(cur,-1)) } else { cur=-1 }
      }
      i+=1
   }
   mut int all_t=0
   for dt in deltas { all_t=all_t+int(dt) }
   if all_t==0 { all_t=1 }
   fn _top(dict table,int limit,str title,int all_t) {
      mut list rows=[]
      for k in table.keys() { rows=rows.append([to_str(k),int(table[k])]) }
      rows=sorted(rows)
      ;; sort by time descending
      mut int a=0
      while a<rows.len {
         mut int b=a+1
         while b<rows.len {
            if int(rows[b][1])>int(rows[a][1]) { def any tmp=rows[a] rows[a]=rows[b] rows[b]=tmp }
            b+=1
         }
         a+=1
      }
      print(title)
      mut int n=0
      for row in rows {
         if n>=limit { break }
         def f64 t=float(row[1])
         print("  "+_pad_left(str.to_fixed(t/1000.0,1),9)+" "+_pad_left(str.to_fixed(100.0*t/float(all_t),1),5)+"%  "+to_str(row[0]))
         n+=1
      }
   }
   _top(self_t,30,"profile self (ms, %):",all_t)
   _top(total_t,40,"profile total (ms, %):",all_t)
}

def list words=files.arguments()
mut str dir_path=""
mut bool renderer_3d=false,show_text=false,mobile=false
mut str keys_arg="KeyW,KeyS",shot="",json_out="",browser="/usr/bin/chromium",trace="",env_arg=""
mut f64 seconds=3.0,min_lit=0.002,profile_s=0.0
mut int i=0
while i<words.len {
   def str w=to_str(words[i])
   if w=="--renderer-3d" { renderer_3d=true }
   elif w=="--text" { show_text=true }
   elif w=="--mobile" { mobile=true }
   elif w=="--keys" || str.startswith(w,"--keys=") {
      if w=="--keys" { if i+1>=words.len { _fail("--keys needs a value") } keys_arg=to_str(words[i+1]) i+=1 }
      else { keys_arg=str._substr(w,7,w.len) }
   } elif w=="--seconds" || str.startswith(w,"--seconds=") {
      if w=="--seconds" { if i+1>=words.len { _fail("--seconds needs a value") } seconds=_parse_f64(to_str(words[i+1]),"--seconds") i+=1 }
      else { seconds=_parse_f64(str._substr(w,10,w.len),"--seconds") }
   } elif w=="--shot" || str.startswith(w,"--shot=") {
      if w=="--shot" { if i+1>=words.len { _fail("--shot needs a value") } shot=to_str(words[i+1]) i+=1 }
      else { shot=str._substr(w,7,w.len) }
   } elif w=="--json" || str.startswith(w,"--json=") {
      if w=="--json" { if i+1>=words.len { _fail("--json needs a value") } json_out=to_str(words[i+1]) i+=1 }
      else { json_out=str._substr(w,7,w.len) }
   } elif w=="--browser" || str.startswith(w,"--browser=") {
      if w=="--browser" { if i+1>=words.len { _fail("--browser needs a value") } browser=to_str(words[i+1]) i+=1 }
      else { browser=str._substr(w,10,w.len) }
   } elif w=="--min-lit" || str.startswith(w,"--min-lit=") {
      if w=="--min-lit" { if i+1>=words.len { _fail("--min-lit needs a value") } min_lit=_parse_f64(to_str(words[i+1]),"--min-lit") i+=1 }
      else { min_lit=_parse_f64(str._substr(w,10,w.len),"--min-lit") }
   } elif w=="--trace" || str.startswith(w,"--trace=") {
      if w=="--trace" { if i+1>=words.len { _fail("--trace needs a value") } trace=to_str(words[i+1]) i+=1 }
      else { trace=str._substr(w,8,w.len) }
   } elif w=="--env" || str.startswith(w,"--env=") {
      if w=="--env" { if i+1>=words.len { _fail("--env needs a value") } env_arg=to_str(words[i+1]) i+=1 }
      else { env_arg=str._substr(w,6,w.len) }
   } elif w=="--profile" || str.startswith(w,"--profile=") {
      if w=="--profile" { if i+1>=words.len { _fail("--profile needs a value") } profile_s=_parse_f64(to_str(words[i+1]),"--profile") i+=1 }
      else { profile_s=_parse_f64(str._substr(w,10,w.len),"--profile") }
   } elif str.startswith(w,"-") { _fail("unrecognized argument: "+w) }
   else { if dir_path!="" { _fail("unexpected argument: "+w) } dir_path=w }
   i+=1
}

if dir_path=="" { _fail("usage: play.ny DIR [--keys W,S] [--seconds N] [--shot OUT.png] [--json OUT.json]") }
mut list errors=[]
mut dict report={}
mut list fail=[]
def dict server=web.http_start(dir_path)

if !bool(server.get("ok",false)) { _fail("cannot start static server") }
def int port=int(server.get("port",0))
def list extra=[]
for a in ARGS { extra=extra.append(a) }
def dict cdp0=web.cdp_launch(browser,extra,1280,720)

if !bool(cdp0.get("ok",false)) {
   _=web.http_stop(server)
   _fail(to_str(cdp0.get("error","failed to launch chromium")))
}

mut dict cdp=cdp0

if mobile {
   cdp=web.cdp_set_viewport(cdp,390,844,2,true)
   cdp=web.cdp_call(cdp,"Emulation.setCPUThrottlingRate",{"rate":4}).get("cdp",cdp)
   cdp=web.cdp_call(cdp,"Emulation.setTouchEmulationEnabled",{"enabled":true,"maxTouchPoints":1}).get("cdp",cdp)
   report["profile"]="mobile 390x844 dpr2 touch cpu/4"
} else {
   cdp=web.cdp_set_viewport(cdp,1280,720,1,false)
   report["profile"]="desktop 1280x720"
}

if trace!="" {
   def str script="(() => { const re = new RegExp("+json.json_encode(trace)+"); const real = WebAssembly.instantiate;\n  window.__trace = {}; WebAssembly.instantiate = async (m, imp) => {\n    for (const [k, f] of Object.entries(imp.env || {})) if (re.test(k) && typeof f === 'function')\n      imp.env[k] = (...v) => { const t = __trace[k] ||= {n: 0, first: []}; t.n++;\n        const r = f(...v); if (t.first.length < 3) t.first.push(v.map(String).join(',') + ' -> ' + String(r)); return r; };\n    return real(m, imp); }; })()"
   cdp=web.cdp_call(cdp,"Page.addScriptToEvaluateOnNewDocument",{"source":script}).get("cdp",cdp)
}

def dict rr=web.cdp_eval_json(cdp,"("+RENDERER+")()",false)
cdp=rr.get("cdp",cdp)
def str renderer=to_str(rr.get("value",""))
report["renderer"]=renderer

if !str.str_contains(renderer,"SwiftShader") {
   print("refusing: WebGL renderer is not SwiftShader: "+renderer)
   _=web.cdp_close(cdp)
   _=web.http_stop(server)
   exit(2)
}

mut bool prof_active=false

if profile_s>0.0 {
   cdp=web.cdp_call(cdp,"Profiler.enable",{}).get("cdp",cdp)
   cdp=web.cdp_call(cdp,"Profiler.setSamplingInterval",{"interval":1000}).get("cdp",cdp)
   cdp=web.cdp_call(cdp,"Profiler.start",{}).get("cdp",cdp)
   prof_active=true
}

def str query=(env_arg!="") ? "?env="+web.url_encode_env(env_arg) : ""
def int t0=monotonic_ns()
def str url="http://127.0.0.1:"+to_str(port)+"/index.html"+query+"#app"
cdp=web.cdp_call(cdp,"Page.navigate",{"url":url}).get("cdp",cdp)
_=web.cdp_wait_for(cdp,"document.readyState === 'complete'",30000,20)

if prof_active {
   def int ms=int(profile_s*1000.0)
   if ms>0 { _=web.cdp_sleep_ms(ms) }
   def dict pr=web.cdp_call(cdp,"Profiler.stop",{})
   cdp=pr.get("cdp",cdp)
   if bool(pr.get("ok",false)) {
      def dict res=pr.get("result",{})
      if is_dict(res) && is_dict(res.get("profile",nil)) { _profile_report(res["profile"]) }
   }
}

def dict wf=web.cdp_wait_for(cdp,"Number(document.getElementById('glCanvas').dataset.presented||0)>0",60000,10)
cdp=wf.get("cdp",cdp)

if bool(wf.get("ok",false)) {
   report["first_frame_ms"]=_round(float(monotonic_ns()-t0)/1000000.0,1)
} else {
   fail=fail.append("no frame presented within 60 s")
}

if fail.len==0 && renderer_3d {
   def dict w3=web.cdp_wait_for(cdp,"document.getElementById('glCanvas').dataset.webgl3dAlpha==='1'",45000,50)
   cdp=w3.get("cdp",cdp)
   if !bool(w3.get("ok",false)) { fail=fail.append("renderer fixture did not become ready") }
   else {
      def dict px=web.cdp_eval_json(cdp,"("+RENDER_PIXELS+")()",false)
      cdp=px.get("cdp",cdp)
      def any pixels=px.get("value",{})
      report["pixels"]=pixels
      if is_dict(pixels) {
         if !(bool(pixels.get("center",false)) && bool(pixels.get("before",false)) && bool(pixels.get("after",false))) {
            fail=fail.append("missing cube, 2D background or HUD")
         }
         def int blue=int(pixels.get("blue",0))
         def list gates=pixels.get("gates",[])
         def int min_gate=1000000000
         for g in gates { if int(g)<min_gate { min_gate=int(g) } }
         if blue<10 || min_gate<64 || int(pixels.get("error",0))!=0 {
            fail=fail.append("missing transparency or gate material, or WebGL error")
         }
         def int shadow=int(pixels.get("shadow",0)),sunlit=int(pixels.get("sunlit",0))
         if shadow<15 || sunlit-shadow<20 {
            fail=fail.append("indexed wall or directional shadow missing")
         }
      }
      if web.cdp_errors(cdp).len>0 { fail=fail.append("browser error during the renderer fixture") }
      if shot!="" { def dict ss=web.cdp_screenshot(cdp,shot) cdp=ss.get("cdp",cdp) }
   }
} elif fail.len==0 {
   _=web.cdp_sleep_ms(500)
   def dict fr=web.cdp_eval_json(cdp,"("+FRAMES+")("+to_str(int(seconds*1000.0))+")",true)
   cdp=fr.get("cdp",cdp)
   def list frames=fr.get("value",[])
   if !is_list(frames) { frames=[] }
   report["frames"]=frames.len
   mut f64 sum_f=0.0
   mut f64 max_f=0.0
   for f in frames {
      def f64 x=float(f)
      sum_f=sum_f+x
      if x>max_f { max_f=x }
   }
   def f64 mean_f=sum_f/float(frames.len>0 ? frames.len : 1)
   report["frame_ms"]={"mean":_round(mean_f,2),"p50":_round(_pct(frames,0.5),2),"p95":_round(_pct(frames,0.95),2),"max":_round(max_f,2)}
   mut int need=int(seconds*5.0)
   if need<5 { need=5 }
   if frames.len<need { fail=fail.append("only "+to_str(frames.len)+" frames in "+to_str(seconds)+" s") }
   def dict b0=web.cdp_eval_json(cdp,"("+SAMPLE+")()",false)
   cdp=b0.get("cdp",cdp)
   def dict base=b0.get("value",{})
   report["size"]=to_str(base.get("w",0))+"x"+to_str(base.get("h",0))
   def f64 lit=float(base.get("lit",0.0))
   report["lit"]=_round(lit,4)
   report["colours"]=int(base.get("colours",0))
   if lit<min_lit {
      fail=fail.append("canvas is blank (lit "+to_str(_round(lit,4))+")")
   }
   cdp=web.cdp_eval(cdp,"document.getElementById('glCanvas').focus()",false).get("cdp",cdp)
   mut list key_names=[]
   for part in str.split(keys_arg,",") {
      def str k=to_str(part)
      if k!="" { key_names=key_names.append(k) }
   }
   mut dict moves={}
   for key in key_names {
      def dict bb=web.cdp_eval_json(cdp,"("+SAMPLE+")()",false)
      cdp=bb.get("cdp",cdp)
      def dict before=bb.get("value",{})
      cdp=web.cdp_key_down(cdp,to_str(key))
      _=web.cdp_sleep_ms(600)
      def dict aa=web.cdp_eval_json(cdp,"("+SAMPLE+")()",false)
      cdp=aa.get("cdp",cdp)
      def dict after=aa.get("value",{})
      cdp=web.cdp_key_up(cdp,to_str(key))
      moves[to_str(key)]=_round(_diff(before,after),4)
      if int(after.get("presented",0))<=int(before.get("presented",0)) {
         fail=fail.append("frames stalled while holding "+to_str(key))
      }
   }
   report["key_change"]=moves
   if key_names.len>0 {
      mut list lat_rows=[]
      for n in range(6) {
         def str key=to_str(key_names[n % key_names.len])
         def str expr="("+LATENCY+")("+json.json_encode(key)+")"
         def dict lr=web.cdp_eval_json(cdp,expr,true)
         cdp=lr.get("cdp",cdp)
         def any lv=lr.get("value",nil)
         if is_dict(lv) { lat_rows=lat_rows.append(lv) }
      }
      mut list ok_lat=[]
      for row in lat_rows {
         if is_dict(row) && float(row.get("ms",-1.0))>=0.0 { ok_lat=ok_lat.append(float(row["ms"])) }
      }
      mut f64 max_l=0.0
      for x in ok_lat { if float(x)>max_l { max_l=float(x) } }
      report["input_latency_ms"]={"p50":_round(_pct(ok_lat,0.5),1),"max":_round(max_l,1),"samples":ok_lat.len}
   }
   if mobile {
      def dict bb=web.cdp_eval_json(cdp,"("+SAMPLE+")()",false)
      cdp=bb.get("cdp",cdp)
      def dict before=bb.get("value",{})
      def dict bx=web.cdp_eval_json(cdp,"(() => { const r=document.getElementById('glCanvas').getBoundingClientRect(); return {x:r.x,y:r.y,width:r.width,height:r.height}; })()",false)
      cdp=bx.get("cdp",cdp)
      def dict box=bx.get("value",{})
      cdp=web.cdp_touch_tap(cdp,int(float(box.get("x",0.0))+float(box.get("width",0.0))/2.0),int(float(box.get("y",0.0))+float(box.get("height",0.0))/2.0))
      _=web.cdp_sleep_ms(300)
      def dict af=web.cdp_eval_json(cdp,"("+SAMPLE+")()",false)
      cdp=af.get("cdp",cdp)
      def dict after=af.get("value",{})
      report["touch_frames"]=int(after.get("presented",0))-int(before.get("presented",0))
   }
   mut f64 max_move=0.0
   for k in moves.keys() {
      def f64 mv=float(moves[k])
      if mv>max_move { max_move=mv }
   }
   if moves.len>0 && max_move<=0.0 { fail=fail.append("held keys did not change the picture") }
   def dict memr=web.cdp_eval_json(cdp,"({js: performance.memory ? performance.memory.usedJSHeapSize : 0, wasm: window.NYTRIX_WASM_DEBUG?.runtime?.()?.memory?.buffer?.byteLength || 0})",false)
   cdp=memr.get("cdp",cdp)
   def dict mem=memr.get("value",{})
   report["memory_mb"]={"js":_round(float(mem.get("js",0))/1048576.0,1),"wasm":_round(float(mem.get("wasm",0))/1048576.0,1)}
   if shot!="" { def dict ss=web.cdp_screenshot(cdp,shot) cdp=ss.get("cdp",cdp) }
}

def dict st=web.cdp_eval(cdp,"document.body.innerText.slice(-400)",false)
cdp=st.get("cdp",cdp)
def str status=to_str(st.get("value",""))

if trace!="" {
   def dict tr=web.cdp_eval_json(cdp,"window.__trace",false)
   cdp=tr.get("cdp",cdp)
   report["trace"]=tr.get("value",{})
}

if show_text {
   def dict tx=web.cdp_eval(cdp,"document.body.innerText",false)
   cdp=tx.get("cdp",cdp)
   print(to_str(tx.get("value","")))
}

def str low_status=str.lower(status)

if str.str_contains(low_status,"runtime error") || str.str_contains(low_status,"load failed") {
   def str flat=str.str_replace(status,"\n"," ")
   def int cut=flat.len>200 ? flat.len-200 : 0
   fail=fail.append("runner reported: "+str._substr(flat,cut,flat.len))
}

;; collect error messages from the shared CDP recorder
for e in web.cdp_errors(cdp) {
   def str es=to_str(e)
   if str.startswith(es,"pageerror: ") { es=str._substr(es,11,es.len) }
   elif str.startswith(es,"console.error: ") { es=str._substr(es,15,es.len) }
   if errors.len<8 { errors=errors.append(es) }
}

_=web.cdp_close(cdp)

;; file byte sizes
mut dict sizes={}
for name in list_dir(dir_path) {
   def str n=to_str(name)
   def str full=ospath.join(dir_path,n)
   if is_file(full) { sizes[n]=files.size(full) }
}

mut dict bytes={}
for k in ["app.wasm","wasm.js","assets.data"] {
   if sizes.contains(k) { bytes[k]=int(sizes[k]) }
}

report["bytes"]=bytes
report["errors"]=errors
report["ok"]=fail.len==0
report["fail"]=fail
_=web.http_stop(server)
def str text=json.json_encode(report)
print(text)

if json_out!="" {
   match file_write(json_out,text+"\n") {
      ok(n) -> { _=n }
      err(e) -> { _=e }
   }
}

if fail.len>0 { exit(1) }
