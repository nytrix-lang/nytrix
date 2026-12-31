;; Stage showcase media and generate panorama stills in a docs build.
use core
use core.os (args, file_exists, file_remove, file_rename, pid, run, run_capture, ticks)
use core.str

fn packets(str video) int {
   def probe=run_capture("ffprobe",["-v","error","-select_streams","v:0","-count_packets","-show_entries","stream=nb_read_packets","-of","csv=p=0",video])
   if int(probe.get("code",1))!=0 { return -1 }
   atoi(strip(probe["stdout"]))
}

mut list argv = args()
mut str out = "build/docs"

if argv.len > 1 { out = to_str(argv[argv.len - 1]) }
def str stage = out + "/tmp/showcase"
mut str master=stage+"/overview.webm"

if argv.len>=3 && argv[argv.len-3]=="--master" { master=to_str(argv[argv.len-2]) }
if endswith(master,"nytrix-overview.webm") {
   ;; Older watchers passed the archival source instead of its delivery file.
   master=_substr(master,0,master.len-len("nytrix-overview.webm"))+"nytrix-playback.webm"
}

def str fallback=_substr(master,0,master.len-5)+".vp9.webm"
def str web = out + "/assets/website"
def str gallery = web + "/rendering/clips"

fn publish(str temp,str target,int status) {
   if status==0 && is_ok(file_rename(temp,target)) { return }
   _=file_remove(temp)
   panic("cannot publish docs media: "+target)
}

;; Build in the same filesystem and rename complete files into place.
;; Open range requests keep their old file even across a concurrent build.
def str prefix=stage+"/.publish-"+to_str(pid())+"-"+to_str(ticks())+"-"

if run("mkdir", ["-p", stage, web, gallery]) != 0 { panic("cannot create docs showcase directories") }
for name in ["pong.png", "breakout.png"] {
   def str src = stage + "/" + name
   if file_exists(src) {
      def str temp=prefix+name
      publish(temp,web+"/"+name,run("cp",["-f",src,temp]))
   }
}

;; Both encoders force the same keyframes. Copy packets without re-encoding.
def list clips = [
   ["intro","0","4","2.3"],
   ["functions","4","39","9.4"],
   ["world","43","10","48.5"],
   ["toolchain","53","8","58.5"]
]

fn cut(str video,str folder,str temp,list shots,str suffix) {
   for clip in shots {
      def str path=folder+"/"+to_str(clip[0])
      def str part=temp+to_str(clip[0])+suffix
      def status=run("ffmpeg",["-nostdin","-y","-xerror","-loglevel","error",
            "-ss",clip[1],"-i",video,"-t",clip[2],"-c","copy",part+".webm"])
      if status!=0 || packets(part+".webm")!=atoi(clip[2])*30 {
         _=file_remove(part+".webm")
         panic("invalid chapter length: "+path)
      }
      if suffix.len==0 && run("ffmpeg",["-nostdin","-y","-xerror","-loglevel","error",
            "-ss",clip[3],"-i",video,"-frames:v","1","-vf","scale=960:-2:flags=lanczos","-pix_fmt","rgb24","-compression_level","3",part+".png"])!=0 {
         _=file_remove(part+".webm")
         _=file_remove(part+".png")
         panic("cannot render poster: "+path)
      }
   }
   for clip in shots {
      for ext in(suffix.len>0 ? [suffix+".webm"] : [".webm",".png"]) {
         publish(temp+clip[0]+ext,folder+"/"+clip[0]+ext,0)
      }
   }
}

;; Use one copy of each identical chapter within the published site.
fn alias_file(str src,str dst) int {
   if run("ln",[src,dst])==0 { return 0 }
   run("cp",[src,dst])
}

if file_exists(master) {
   def str video=prefix+"overview.webm"
   ;; Keep the examples local on fresh builds and on manual-server reloads.
   def str sources=web+"/rendering/source"
   assert(run("mkdir",["-p",sources])==0,"create source folder")
   for row in [["core/os/render/viewer/film/","signals.ny"],["core/os/render/viewer/film/","knot.ny"],
      ["core/comp/tools/film/","frame.ny"],["core/os/render/viewer/graphics/voxel/","terrain.ny"],
      ["core/os/render/viewer/film/","stack.ny"]] {
      def str temp=prefix+row[1]+".txt"
      publish(temp,sources+"/"+row[1]+".txt",run("cp",[row[0]+row[1],temp]))
   }
   ;; Isolate the source export from changes in the published site.
   if run("cp",[master,video])!=0 {
      _=file_remove(video)
      panic("cannot stage overview")
   }
   ;; Check the cut as well as its duration. The surface pass starts
   ;; at a forced keyframe, so a seek must land exactly at its boundary.
   def surface=run_capture("ffprobe",["-v","error","-select_streams","v:0","-read_intervals","28%+#1",
         "-show_entries","packet=pts_time","-of","csv=p=0",video])
   if strip(surface["stdout"])!="28.000000" || packets(video)!=1830 {
      _=file_remove(video)
      panic("unknown overview edit, regenerate the film with cut.ny")
   }
   def str alternate=prefix+"overview.vp9.webm"
   assert(run("cp",[fallback,alternate])==0 && packets(alternate)==1830,"regenerate playback with film/showcase.ny")
   cut(alternate,gallery,prefix,clips,".vp9")
   cut(video,gallery,prefix,clips,"")
   publish(alternate,web+"/overview.vp9.webm",0)
   def str studio=prefix+"studio.webm"
   publish(studio,web+"/studio.webm",alias_file(gallery+"/world.webm",studio))
   def str knot=prefix+"knot.webm"
   publish(knot,web+"/knot.webm",run("ffmpeg",["-nostdin","-y","-xerror","-loglevel","error",
            "-ss","22","-i",video,"-t","6","-c","copy",knot]))
   def str still=prefix+"studio.jpg"
   publish(still,web+"/studio.jpg",run("ffmpeg",["-nostdin","-y","-xerror","-loglevel","error",
            "-ss","51.4","-i",video,"-frames:v","1","-q:v","1",still]))
   publish(video,web+"/overview.webm",0)
   ;; Retire only the previous edit's generated chapters.
   for name in ["landscapes","geometry","gameplay"] {
      for ext in [".webm",".vp9.webm",".png"] {
         def old=gallery+"/"+name+ext
         if file_exists(old) { _=file_remove(old) }
      }
   }
   for path in [web+"/hall.webm",web+"/mesh.webm",gallery+"/garage.webm",gallery+"/garage.png",
      gallery+"/systems.webm",gallery+"/systems.png"] {
      if file_exists(path) { _=file_remove(path) }
   }
}

print("PUBLISH-OK",web)
