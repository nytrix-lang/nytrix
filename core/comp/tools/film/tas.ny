;; One session per take, fixed 60 Hz simulation, offscreen Vulkan.
;; Run from the checkout root. The default writes a standalone lossless
;; course clip. Chapter mode keeps the raw plates in tmpfs for cut.ny.
;;
;; NY_TAS_CHAPTER=world or controller     record one of the two plates
;; NY_TAS_PREFLIGHT=1                    estimate ticks without saving frames
;; NY_TAS_VERIFY=1                       recheck an existing chapter and its raw frames
;; NY_TAS_EDITOR                         override build/agentplay/tas-editor
;; Standalone overrides: NY_TAS_OUT, NY_TAS_SPAWN, NY_TAS_ROUTE, NY_TAS_STEPS,
;; NY_TAS_HOLD_MS, NY_TAS_TAIL, NY_TAS_RAW_DIR and NY_TAS_KEEP=1.
use core
use core.common as cm
use core.os.render.viewer.engine.world.exhibits.plan as plan
use core.math (max)
use core.os (run,run_capture,file_exists,is_dir,file_read,file_write,file_remove,file_rename,pid,exit)
use core.os.fs as fs
use core.str (find,split,strip,atoi,atof,str_slice)

fn env_or(str key,str fallback) str {
   def str value=cm.env_trim(key)
   value.len>0 ? value : fallback
}

def chapter=cm.env_trim("NY_TAS_CHAPTER")
def world=chapter=="world"
def controller=chapter=="controller"
def plate=world || controller
def recheck=cm.env_trim("NY_TAS_VERIFY")=="1"
assert(!recheck || plate,"verification requires a chapter")
assert(plate || chapter=="","unknown chapter")

fn court_z(f64 z) str { to_str(plan.DRILL_Z+z) }
def movement="-7.2,"+court_z(-79.3)+":jump;0,"+court_z(-77.0)+":kick;-12,"+court_z(-73.0)+":roll;-12,"+court_z(-61.0)+":front;"+
"5,"+court_z(-55.0)+":dash;6.8,"+court_z(-49.0)+":back;6.8,"+court_z(-40.0)+":jump;6.8,"+court_z(-37.0)+":roll;"

;; End the short chapter on the rollout. The standalone recorder keeps
;; the full climb, breach, sentries and flight for controller regression.
def excerpt=movement+"5.18,"+court_z(-37.0)+":run"
def default_route=movement+"0,"+court_z(-39.0)+":run;0,"+court_z(-51.0)+":climb;0,"+court_z(-56.0)+":run;0,"+court_z(-61.0)+":burst;"+
"0,"+court_z(-59.4)+":run;2,"+court_z(-64.0)+":burst;139,"+court_z(-55.0)+":fly"
def stem=plate ? "build/agentplay/"+chapter : "build/agentplay/tas"
def str editor=env_or("NY_TAS_EDITOR","build/agentplay/tas-editor")
def str output=env_or("NY_TAS_OUT","build/exports/nytrix-run.webm")
def start="-17.65,1.9,"+court_z(-79.3)+",90,-7"
def str spawn=world ? "0,0.18,0,35,-14" : controller ? start : env_or("NY_TAS_SPAWN",start)
def str route=world ? "5,-7:run" : controller ? excerpt : env_or("NY_TAS_ROUTE",default_route)
def course=controller || route==default_route
def int controller_frames=420
def int steps=plate ? 2 : atoi(env_or("NY_TAS_STEPS","2"))
def int hold_ms=atoi(env_or("NY_TAS_HOLD_MS","3050"))
def int tail=atoi(env_or("NY_TAS_TAIL","34"))

if steps<1 { steps=1 }
if tail<0 { tail=0 }
def str name=world ? "orbit" : "run"
def width=world ? "2060" : "2160"
def str raw=plate ? "/dev/shm/ny30-"+name : env_or("NY_TAS_RAW_DIR","/dev/shm/nytrix-tas")
assert(is_dir("/dev/shm") && find(raw,"/dev/shm/")==0 && find(raw,"..")<0,"use a fresh directory in /dev/shm")
def bool keep=cm.env_trim("NY_TAS_KEEP")=="1"
assert(run("mkdir",["-p","build/agentplay"])==0,"create log folder")

if !recheck && !file_exists(editor) {
   print("building",editor)
   assert(run("build/release/ny",["-O2","-o",editor,"etc/labs/editor.ny"])==0,"build editor")
}

def int slash=output.len-1
while slash>=0 && load8(output,slash)!=47 { slash-=1 }

if slash>0 {
   def str folder=str_slice(output,0,slash)
   assert(run("mkdir",["-p",folder])==0,"create "+folder)
}

;; Both passes use offscreen Vulkan and the same scene and controller.
fn launch(str log,list extra) int {
   def icd="/usr/share/vulkan/icd.d/radeon_icd.json"
   mut list opts=["-u","DISPLAY","-u","WAYLAND_DISPLAY","-u","WAYLAND_SOCKET",
      "NYTRIX_CACHE_DIR=/tmp/ny-show/cache","NYTRIX_VK_ALLOW_HEADLESS=1","NY_UI_BACKEND=none","NY_UI_HEADLESS=1",
      "NY_UI_HEADLESS_GUI=1","NY_UI_OFFSCREEN_CAPTURE=1","NY_UI_RENDER_FALLBACK=0","NY_AUDIO_BACKEND=none",
      "NY_EDITOR_BOOT=0","NY_UI_TAA=0","NY_UI_FXAA=1","NY_UI_MSAA=1","NY_SAVE=0","NY_PLAY=1","NY_BENCH=1","NY_UI_STATS=0","NY_TAS_CLEAN=1",
      "NY_SPAWN="+spawn,"NY_TAS="+route,"NY_TAS_HOLD_MS="+to_str(hold_ms)]
   if file_exists(icd) { opts=opts.append("VK_DRIVER_FILES="+icd) }
   opts=opts.append("NY_CLOUD_COVER=18")
   if world || course { opts=opts.append("NY_TAS_AUDIT=1") }
   if world {
      opts=opts+["NY_VOXEL_PRELOAD=1","NY_TERRAIN_SURFACE=blocks","NY_VOXEL_VIEW=12","NY_VOXEL_WORKERS=14","NY_TERRAIN_SHAPE=0","NY_TAS_ASCENT=105","NY_UI_DUMP_FOV=78"]
   } else {
      opts=opts+["NY_HELD="+(course ? "1" : env_or("NY_HELD","1")),"NY_TARGET_TRACE=1","NY_TAS_COURSE="+(course ? "1" : "0")]
      if course {
         opts=opts+["NY_TAS_BOOM_CM=350","NY_UI_DUMP_FOV=74","NY_DAY_MINUTES=0","NY_DAY_HOUR=14","NY_SENTRY_TRACE=1","NY_GLASS_TRACE=1"]
      }
   }
   def result=run_capture("env",opts+extra+["timeout","1800",editor,"--engine","-vk","--headless",
         world ? "--museum-terrain" : "--museum-lab","--physics","follow","--physics","play"],nil,false)
   assert(is_ok(file_write(log,result["stdout"])),"save "+log)
   int(result["code"])
}

fn check_gpu(str log,str path) {
   for fault in ["VK_ERROR_DEVICE_LOST","GPUVM fault","context is lost","device lost"] {
      assert(find(log,fault)<0,"GPU fault in "+path)
   }
}

;; Estimate the frame budget with 600 fixed steps per preflight frame.
def str prelog=stem+"-preflight.log"

if !recheck { assert(launch(prelog,["NY_TAS_STEPS=600","NY_UI_WIDTH=640","NY_UI_HEIGHT=360","NY_UI_WINDOW_W=640","NY_UI_WINDOW_H=360","NY_UI_TIMEOUT=20"])==0,"preflight") }
def pre_result=file_read(prelog)
assert(is_ok(pre_result),"read "+prelog)
def str pre=unwrap(pre_result)
check_gpu(pre,prelog)
mut int ticks=0
mut bool complete=false
mut bool blocked=false
for line in split(pre,"\n") {
   def str row=to_str(line)
   if find(row,"[tas] complete")>=0 {
      def list words=split(strip(row)," ")
      for i in range(words.len) {
         if to_str(words[i])=="ticks" && i>0 { ticks=atoi(to_str(words[i-1])) }
      }
      complete=ticks>0
   }
   if find(row,"[tas] blocked")>=0 { blocked=true print("blocked:",row) }
}

assert(complete,"route did not complete; inspect "+prelog)
assert(!blocked,"route blocked; inspect "+prelog)

;; Streamed collision can differ during fast-forward. Check the real take too.
def int frames=world ? 462 : controller ? controller_frames : ticks/steps+1+tail
assert(frames<=3600 && frames*steps>ticks,"route exceeds the frame budget")
print("route",ticks,"ticks",frames,"frames")

if cm.env_trim("NY_TAS_PREFLIGHT")=="1" { print("PREFLIGHT-OK",name) exit(0) }
if !recheck { assert(run("mkdir",[raw])==0,"need a fresh directory: "+raw) }
def caplog=stem+"-capture.log"
def cap=["NY_TAS_STEPS="+to_str(steps),"NY_TAS_FRAMES="+raw,"NY_TAS_RAW=1","NY_TAS_LENGTH="+to_str(frames),
   "NY_TAS_FPS=30","NY_UI_WIDTH="+width,"NY_UI_HEIGHT=1080","NY_UI_WINDOW_W="+width,"NY_UI_WINDOW_H=1080",
   "NY_UI_TIMEOUT=150","NY_TAS_STUDIO="+(world ? "93" : "0")]

if !recheck { assert(launch(caplog,cap)==0,"capture") }
def result=file_read(caplog)
assert(is_ok(result),"read "+caplog)
def str actual=unwrap(result)
check_gpu(actual,caplog)
assert(split(actual,"[tas] begin").len==2,"route restarted during capture")
assert(find(actual,"[tas] complete")>=0 && find(actual,"[tas] blocked")<0 && find(actual,"[take] saved "+to_str(frames)+" frames")>=0,"inspect "+caplog)

if course {
   mut bool wall=false,roll=false,front=false,back=false,dash=false,vault=false,climb=false,thrust=false
   mut bool hit=false
   mut int last_tick=0
   for line in split(actual,"\n") {
      if find(line,"[sentry] ")==0 && find(line," damage ")>=0 { hit=true }
      if find(line,"[tas] sample ")!=0 { continue }
      def fields=split(strip(line)," ")
      assert(fields.len==16,"malformed controller sample")
      def int sample=atoi(to_str(fields[2]))
      assert(sample==last_tick+6,"gap in controller samples at "+to_str(sample))
      last_tick=sample
      if atoi(to_str(fields[5]))!=0 { wall=true }
      if to_str(fields[6])=="true" { vault=true }
      if atof(to_str(fields[7]))>0.0 { roll=true }
      if atof(to_str(fields[8]))>0.0 {
         if to_str(fields[9])=="0" { front=true }
         if to_str(fields[9])=="1" { back=true }
      }
      if atoi(to_str(fields[10]))>0 { dash=true }
      if atof(to_str(fields[12]))>0.01 { climb=true }
      thrust=to_str(fields[14])=="true" && atof(to_str(fields[15]))>0.0
   }
   assert(wall && roll && front && back && dash && vault,"missing movement in "+caplog)
   if controller {
      assert(ticks>=frames*steps-24 && find(actual,"[tas] complete 9 legs "+to_str(ticks)+" ticks")>=0 &&
         last_tick==ticks-ticks%6,"rollout did not finish in the fade")
   } else {
      assert(find(actual,"[tas] complete 15 legs")>=0 && climb,"incomplete course")
      assert(find(actual,"[wall] broken")>=0 && find(actual,"fire hit")>=0,"missing breach or sentry fire")
      assert(hit,"runner did not hit a sentry")
      assert(thrust,"finish in powered flight")
   }
}

if world { assert(find(actual,"[take] ascent 450")>=0 && find(actual,"[take] Studio 369")>=0,"missing globe or editor reveal") }
print("LOG-OK",name,frames)
assert(is_dir(raw) && fs.list_dir(raw).len==frames,"wrong frame count")
for i in range(frames) { assert(file_exists(raw+"/frame-"+to_str(i)+".rgba"),"missing frame") }
def inputs=["-nostdin","-loglevel","error","-xerror","-y","-f","image2","-pixel_format","rgba","-video_size",width+"x1080",
   "-vcodec","rawvideo","-framerate","30","-start_number","0","-i",raw+"/frame-%d.rgba"]
assert(run("ffmpeg",inputs+["-vf","select='not(mod(n,"+to_str(max(1,frames/9))+"))',scale=400:-2,tile=3x3","-frames:v","1",stem+"-sheet.png"])==0,"contact sheet")

if plate { print("PLATE-OK",chapter,frames,raw) exit(0) }
def str part=output+"."+to_str(pid())+".webm"
assert(run("ffmpeg",inputs+["-vf","crop=2060:1080:50:0,scale=iw:ih:out_color_matrix=bt709:out_range=tv,format=yuv420p",
         "-an","-c:v","libvpx-vp9","-lossless","1","-b:v","0","-deadline","good","-cpu-used","4",
         "-row-mt","1","-threads","8","-pix_fmt","yuv420p","-colorspace","bt709","-color_primaries","bt709",
         "-color_trc","bt709","-color_range","tv",part])==0,"encode lossless VP9")
def probe=run_capture("ffprobe",["-v","error","-select_streams","v:0","-count_packets",
      "-show_entries","stream=codec_name,width,height,r_frame_rate,nb_read_packets","-of","csv=p=0",part])
assert(int(probe["code"])==0 && strip(probe["stdout"])=="vp9,2060,1080,30/1,"+to_str(frames),"check "+part)
assert(is_ok(file_rename(part,output)),"publish "+output)

if !keep {
   for i in range(frames) { _=file_remove(raw+"/frame-"+to_str(i)+".rgba") }
   _=fs.remove_dir(raw)
}

print("TAS-OK",output,frames,"frames",ticks,"preflight ticks")
