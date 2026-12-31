;; Encode each delivery format once from the native lossless master.
;; The docs player and all stream-copied chapters share the same frames.
use core
use core.os (args,run,run_capture,file_remove,pid)
use core.str (strip)
use core.common as cm

def argv=args()
def encode_only=argv.len>=3 && to_str(argv[argv.len-2])=="--encode-only"
def base=encode_only ? to_str(argv[argv.len-1]) : "build/exports"
def master=base+"/nytrix-overview.webm"
def playback=base+"/nytrix-playback"
def suffix="."+to_str(pid())
def keys="0,4,22,28,33,38,43,53"

fn check(str path,str codec) {
   def probe=run_capture("ffprobe",["-v","error","-select_streams","v:0","-count_packets",
         "-show_entries","stream=codec_name,width,height,r_frame_rate,nb_read_packets","-of","csv=p=0",path])
   assert(strip(probe["stdout"])==codec+",2060,980,30/1,1830","invalid overview: "+path)
}

fn encode() {
   check(master,"vp9")
   def temp=playback+suffix
   def colour=["-pix_fmt","yuv420p","-colorspace","bt709","-color_primaries","bt709",
      "-color_trc","bt709","-color_range","tv","-force_key_frames",keys,"-g","60"]
   ;; Constrain the terrain ascent. Keep the native pixels,
   ;; timestamps and frame count, with neither temporal filters nor scaling.
   def rc=run("ffmpeg",["-nostdin","-loglevel","error","-xerror","-y","-threads","10","-i",master,
         "-an","-c:v","libsvtav1","-crf","28","-preset","5","-maxrate","24M","-bufsize","28M",
         "-svtav1-params","tune=0:enable-tf=0:film-grain=0:lp=4"]+colour+["-cues_to_front","1",temp+".webm",
         "-an","-c:v","libvpx-vp9","-b:v","16M","-crf","19","-maxrate","24M","-bufsize","28M",
         "-deadline","good","-cpu-used","4","-row-mt","1","-tile-columns","2","-threads","14",
         "-lag-in-frames","0","-auto-alt-ref","0"]+colour+["-cues_to_front","1",temp+".vp9.webm",
         "-an","-c:v","libx264","-preset","fast","-crf","15","-maxrate","24M","-bufsize","32M",
         "-threads","12"]+colour+["-movflags","+faststart",temp+".mp4"])
   if rc!=0 {
      _=file_remove(temp+".webm")
      _=file_remove(temp+".vp9.webm")
      _=file_remove(temp+".mp4")
      panic("cannot encode playback files")
   }
   check(temp+".webm","av1")
   check(temp+".vp9.webm","vp9")
   check(temp+".mp4","h264")
   for ext in [".mp4",".vp9.webm",".webm"] {
      assert(run("mv",[temp+ext,playback+ext])==0,"publish "+ext)
   }
}

if !encode_only && cm.env_truthy("NY_FILM_REUSE_PLAYBACK") {
   check(playback+".webm","av1")
   check(playback+".vp9.webm","vp9")
} else { encode() }

if !encode_only {
   def stage=cm.env_trim("NY_FILM_OUT")
   def out=stage.len>0 ? stage : "build/docs/tmp/showcase"
   assert(run("mkdir",["-p",out])==0,"showcase folder")
   def temp=out+"/overview"+suffix+".webm"
   assert(run("cp",[playback+".webm",temp])==0,"stage AV1")
   def fallback=out+"/overview"+suffix+".vp9.webm"
   assert(run("cp",[playback+".vp9.webm",fallback])==0,"stage VP9")
   assert(run("mv",[fallback,out+"/overview.vp9.webm"])==0,"publish VP9")
   for row in [["knot","22","6"],["studio","43","10"],["surface","28","15"]] {
      def path=out+"/"+row[0]
      def part=path+suffix+".webm"
      assert(run("ffmpeg",["-nostdin","-loglevel","error","-y","-ss",row[1],"-i",temp,"-t",row[2],"-c","copy",part])==0,"extract "+path)
      assert(run("mv",[part,path+".webm"])==0,"publish "+path)
   }
   assert(run("ffmpeg",["-nostdin","-loglevel","error","-y","-ss","51.4","-i",temp,"-frames:v","1","-q:v","1",out+"/studio.jpg"])==0,"studio poster")
   assert(run("mv",[temp,out+"/overview.webm"])==0,"publish overview")
   for stale in ["hall","mesh","garage"] { _=file_remove(out+"/"+stale+".webm") }
   print("SHOWCASE-OK",out)
}
