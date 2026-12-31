;; Two signals form a curve, then the torus example takes it into 3D.
;; The editor and library sequences follow the native surface.
use core
use core.os (run,run_capture,file_exists)
use core.common as cm
use core.str (strip)

mut str root=cm.env_trim("NY_REEL")

if root.len==0 { root="build/presentation" }
def master="build/exports/nytrix-overview.mp4"
def temp=master+".new.mp4"
def web="build/exports/nytrix-overview.webm"
def web_temp=web+".new.webm"
def keys="0,4,22,28,33,38,43,53"

fn verify(str file,int count) {
   def probe=run_capture("ffprobe",["-v","error","-select_streams","v:0","-count_packets","-show_entries","stream=width,height,r_frame_rate,nb_read_packets","-of","csv=p=0",file])
   assert(strip(probe["stdout"])=="2060,980,30/1,"+to_str(count),"invalid master or take: "+file)
}

assert(run("mkdir",["-p","build/exports"])==0,"export folder")
mut list inputs=["-nostdin","-loglevel","error","-xerror","-y","-filter_complex_threads","6"]
for row in [["orbit",162,462,"2060x1080"],["frame",0,450,"2160x1080"]] {
   def dir="/dev/shm/ny30-"+row[0]
   assert(file_exists(dir+"/frame-"+to_str(int(row[2])-1)+".rgba"),"missing "+dir)
   inputs=inputs+["-threads","1","-f","image2","-framerate","30","-pixel_format","rgba","-video_size",row[3],
      "-vcodec","rawvideo","-start_number",to_str(row[1]),"-i",dir+"/frame-%d.rgba"]
}

for name in ["mark","pipeline","knot","stack","titles","surface"] {
   inputs=inputs+["-threads","1","-width","2160","-height","1080","-framerate","30","-i",root+"/"+name+"/frame%04d.svg"]
}

def convert="scale=iw:ih:out_color_matrix=bt709:out_range=tv,format=yuv420p,setsar=1,settb=1/30,setpts=N"

;; Preserve the full width of the terrain take. The other camera and vector plates
;; have 50 pixels of overscan per side. All times are local to the take.
def wide=convert+",crop=2060:1080:50:0"
def notes="format=yuva420p,crop=2060:1080:50:0,settb=1/30,setpts=N"
def edit="[0:v]trim=end_frame=300,"+convert+",fade=in:n=9,fade=out:s=292:n=8[w];"+
"[6:v]trim=end_frame=300,"+notes+"[worldtitles];[w][worldtitles]overlay=shortest=1[terrain];"+
"[2:v]"+wide+"[logo];[3:v]"+wide+"[program];"+
"[4:v]"+wide+",fade=in:n=7,fade=out:s=172:n=8[knot];[5:v]"+wide+"[stack];"+
"[1:v]trim=end_frame=450,"+wide+"[mesh];[7:v]trim=end_frame=450,"+notes+"[stats];"+
"[mesh][stats]overlay=shortest=1,fade=in:n=8,fade=out:s=442:n=8[surface];"+
"[logo][program][knot][surface][terrain][stack]concat=n=6:v=1:a=0,crop=2060:980:0:50,split=2[v][vp]"

;; VP9 lossless preserves every post-composition pixel. All size changes are
;; explicit crops; there is no scaling or denoising in the delivery path.
assert(run("ffmpeg",inputs+["-filter_complex",edit,"-map","[v]","-an","-c:v","libx264","-qp","0",
         "-preset","medium","-threads","12","-pix_fmt","yuv420p","-colorspace","bt709","-color_primaries","bt709",
         "-color_trc","bt709","-color_range","tv","-movflags","+faststart","-r","30","-force_key_frames",keys,temp,
         "-map","[vp]","-an","-c:v","libvpx-vp9","-lossless","1",
         "-b:v","0","-deadline","good","-cpu-used","4","-row-mt","1","-tile-columns","2","-threads","14",
         "-auto-alt-ref","0","-lag-in-frames","0","-g","90","-pix_fmt","yuv420p","-colorspace","bt709","-color_primaries","bt709",
         "-color_trc","bt709","-color_range","tv","-r","30","-force_key_frames",keys,"-cues_to_front","1",web_temp])==0,"edit film")
verify(temp,1830)
verify(web_temp,1830)
assert(run("mv",[temp,master])==0,"publish lossless MP4")
assert(run("mv",[web_temp,web])==0,"publish lossless VP9")
print("CUT-OK",master,web,1830)
