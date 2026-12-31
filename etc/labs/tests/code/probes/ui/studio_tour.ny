;; Capture Studio on an active display and optionally exercise the Museum browser.
use core
use core.str as str
use core.math as math
use core.math.parse.data.json as json
use core.math.parse.img.png as png
use core.os (args,getcwd,file_read,file_write,file_exists,is_file,is_dir,monotonic_ns)
use core.os.path as ospath
use core.os.fs as fs
use core.comp.tools.project.files as files

SHOTS = ["full_editor", "browser_hierarchy", "inspector_renderer"]

fn _abs(str p) str {
   ospath.is_abs(p) ? ospath.normalize(p) : ospath.normalize(getcwd()+"/"+p)
}

fn _repo_root() str {
   mut str p=to_str(args()[0])
   if !ospath.is_abs(p) { p=getcwd()+"/"+p }
   mut str r=ospath.dirname(p)
   for i in range(6) { r=ospath.dirname(r) }
   r
}

fn _decode_png(str path) dict {
   match file_read(path) {
      ok(data) -> {
         def im=png.decode(data)
         if !is_dict(im) { files.fail("cannot decode PNG "+path) }
         return im
      }
      err(e) -> { _=e files.fail("cannot read "+path) }
   }
   {}
}

fn _pixel(any data, int idx) int { load32(data, idx*4) }

fn _compare(str image, str baseline) dict {
   def dict im=_decode_png(image)
   def int w=int(im.get("width",0)),h=int(im.get("height",0))
   def any data=im.get("data",0)
   ;; blank check: max channel range < 16
   mut int rmin=255,rmax=0,gmin=255,gmax=0,bmin=255,bmax=0
   def int n=w*h
   mut int i=0
   while i<n {
      def int px=_pixel(data,i)
      def int r=px & 255,g=(px>>8)&255,b=(px>>16)&255
      if r<rmin { rmin=r }
      if r>rmax { rmax=r }
      if g<gmin { gmin=g }
      if g>gmax { gmax=g }
      if b<bmin { bmin=b }
      if b>bmax { bmax=b }
      i+=1
   }
   mut int spread=rmax-rmin
   if gmax-gmin>spread { spread=gmax-gmin }
   if bmax-bmin>spread { spread=bmax-bmin }
   if spread<16 { files.fail("blank image "+image) }
   mut dict row={"size":[w,h]}
   if baseline!="" {
      def str base_path=ospath.join(baseline,ospath.basename(image))
      if !file_exists(base_path) { files.fail("missing baseline "+base_path) }
      def dict ref=_decode_png(base_path)
      def int rw=int(ref.get("width",0)),rh=int(ref.get("height",0))
      if rw!=w || rh!=h { files.fail("size changed for "+ospath.basename(image)) }
      def any rdata=ref.get("data",0)
      mut f64 sum_abs=0.0
      mut int low_count=0
      mut int j=0
      while j<n {
         def int p1=_pixel(data,j),p2=_pixel(rdata,j)
         def int r1=p1&255,g1=(p1>>8)&255,b1=(p1>>16)&255
         def int r2=p2&255,g2=(p2>>8)&255,b2=(p2>>16)&255
         def int dr=math.abs(r1-r2),dg=math.abs(g1-g2),db=math.abs(b1-b2)
         sum_abs=sum_abs+float(dr+dg+db)
         def int luma=(dr*19595+dg*38470+db*7471+32768)>>16
         if luma<=16 { low_count+=1 }
         j+=1
      }
      def f64 mean_err=sum_abs/float(n>0 ? n : 1)/3.0
      def int total=n>0 ? n : 1
      row["mean_error"]=mean_err
      row["changed"]=1.0-float(low_count)/float(total)
   }
   row
}

fn _capture(str root, str editor, str out, str backend) str {
   def str work=files.scratch("/tmp")
   def str home=work
   def str project=home+"/project"
   if !is_ok(fs.make_dir(project)) { files.fail("cannot create "+project) }
   mut str shots=""
   for shot in SHOTS { shots=shots+backend+"-"+to_str(shot)+".png\t"+to_str(shot)+"\n" }
   def str log=out+"/"+backend+".log"
   mut list env_args=[
      "HOME="+work,
      "XDG_CONFIG_HOME="+work,
      "NYTRIX_ROOT="+root,
      "NY_UI_POST_LOAD_CMD=focus",
      "NY_UI_GUI_DUMP_SUITE_FILE=",
      "NY_UI_GUI_DUMP_SUITE_LIST="+shots,
      "NY_UI_GUI_DUMP_SUITE_DIR="+out,
      "NY_UI_GUI_DUMP_SUITE_EXIT=1",
      "NY_UI_GUI_DUMP_SUITE_SETTLE_FRAMES=6",
      "NY_UI_FRAME_HASH_LOCK=1",
      "NY_UI_PARITY_LOCK_STATS=1",
      "NY_UI_WINDOW_W=1180",
      "NY_UI_WINDOW_H=740",
      "NY_EDITOR_START_W=1180",
      "NY_EDITOR_START_H=740",
      "NY_EDITOR_BOOT=0",
      "NY_EDITOR_PROJECT_ROOT="+project,
      "NY_EDITOR_LSP=0",
      "NY_UI_TIMEOUT=90",
      "NY_UI_RENDER_FALLBACK=0",
      "NY_UI_SCALE=1",
      "NY_PAD_OFF=1",
      "NY_AUDIO_BACKEND=none",
      "NY_SAVE=0",
      "NY_WIND_TIME=42"
   ]
   mut list cmd=["/bin/sh","-c","cd \"$1\" || exit 127; log=\"$2\"; shift 2; \"$@\" > \"$log\" 2>&1","sh",root,log,"/usr/bin/env"]
   for e in env_args { cmd=cmd.append(e) }
   cmd=cmd.append(editor)
   cmd=cmd.append("--engine")
   cmd=cmd.append("-"+backend)
   cmd=cmd.append("--studio")
   cmd=cmd.append("load")
   cmd=cmd.append("etc/assets/models/tests/material-variants.glb")
   def dict r=files.run(cmd,180)
   files.tidy()
   if int(r.get("code",1))!=0 {
      def str said=file_exists(log) ? files.text(log) : ""
      files.fail("editor capture failed ("+to_str(r.get("code",1))+")\n"+said)
   }
   ""
}

def list words=files.arguments()
mut str out_arg="",editor_arg="",web_arg="",baseline_arg=""
mut int i=0
while i<words.len {
   def str w=to_str(words[i])
   if w=="--editor" || str.startswith(w,"--editor=") {
      if w=="--editor" { if i+1>=words.len { files.fail("--editor needs a value") } editor_arg=to_str(words[i+1]) i+=1 }
      else { editor_arg=str._substr(w,9,w.len) }
   } elif w=="--web" || str.startswith(w,"--web=") {
      if w=="--web" { if i+1>=words.len { files.fail("--web needs a value") } web_arg=to_str(words[i+1]) i+=1 }
      else { web_arg=str._substr(w,6,w.len) }
   } elif w=="--baseline" || str.startswith(w,"--baseline=") {
      if w=="--baseline" { if i+1>=words.len { files.fail("--baseline needs a value") } baseline_arg=to_str(words[i+1]) i+=1 }
      else { baseline_arg=str._substr(w,11,w.len) }
   } elif str.startswith(w,"-") { files.fail("unrecognized argument: "+w) }
   else { if out_arg!="" { files.fail("unexpected argument: "+w) } out_arg=w }
   i+=1
}

if out_arg=="" { files.fail("usage: studio_tour.ny OUT [--editor PATH] [--web PATH] [--baseline PATH]") }
if web_arg=="" && editor_arg=="" { files.fail("specify --editor and/or --web") }
def str root=_repo_root()
def str out=_abs(out_arg)

if file_exists(out) || is_dir(out) { files.fail("output already exists: "+out) }
files.make_dirs(out)
mut dict report={}
mut list failed=[]

if editor_arg!="" {
   def str editor=_abs(editor_arg)
   def str baseline=baseline_arg!="" ? _abs(baseline_arg) : ""
   for backend in ["gl","vk"] {
      _=_capture(root,editor,out,backend)
      for shot in SHOTS {
         def str name=to_str(backend)+"-"+to_str(shot)+".png"
         report[name]=_compare(out+"/"+name,baseline)
      }
   }
}

if web_arg!="" {
   def str web=_abs(web_arg)
   def str runner=root+"/etc/labs/tests/lang/interop/ny/web/play.ny"
   def str ny=root+"/build/release/ny-full"
   if !is_file(ny) { ny="build/release/ny-full" }
   def dict result=files.run([ny,"--run=jit","--warn=none","-O1",runner,web,"--seconds","6","--shot",out+"/web.png","--json",out+"/web.json"],300)
   if int(result.get("code",1))!=0 { failed=failed.append("web gameplay") }
   def str baseline=baseline_arg!="" ? _abs(baseline_arg) : ""
   if file_exists(out+"/web.png") { report["web.png"]=_compare(out+"/web.png",baseline) }
}

for name in report.keys() {
   def any row=report[name]
   if is_dict(row) {
      def f64 me=float(row.get("mean_error",0.0))
      def f64 ch=float(row.get("changed",0.0))
      if me>2.0 || ch>0.02 { failed=failed.append(to_str(name)) }
   }
}

def dict payload={"frames":report,"failed":failed}
match file_write(out+"/tour.json",json.json_encode(payload)) {
   ok(n) -> { _=n }
   err(e) -> { _=e files.fail("cannot write tour.json") }
}

if failed.len>0 {
   eprint("Tour failed "+str.join(failed,", "))
   exit(1)
}

print(to_str(report.len)+" frames passed")
