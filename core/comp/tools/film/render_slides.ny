;; Encode Ny presentation frames as silent VP9. Requires rsvg-convert and FFmpeg.
;;
;;   ny core/comp/tools/film/render_slides.ny FRAMES VIDEO [--fps N]
use core
use core.str as str
use core.os (file_exists,exit,thread_spawn_call,thread_join)
use core.os.fs as fs
use core.os.io as io
use core.os.path as ospath
use core.os.subprocess as sub
use core.comp.tools.project.files as files

fn _die(str why,int code=1) {
   eprint(why)
   exit(code)
}

fn _drain(any p) str { io.recv_all(p,65536) }

fn _int(str text) int {
   mut bool digit=false
   for i in range(text.len) {
      def c=load8(text,i)
      if c>=48 && c<=57 { digit=true }
      else { _die("invalid int value: '"+text+"'",2) }
   }
   if !digit && text.len>0 { _die("invalid int value: '"+text+"'",2) }
   str.atoi(text)
}

def list words=files.arguments()
mut list positional=[]
mut int fps=30
mut int i=0
while i<words.len {
   def str w=to_str(words[i])
   if w=="--fps" {
      if i+1>=words.len { _die("argument --fps: expected one argument",2) }
      fps=_int(to_str(words[i+1]))
      i+=1
   } elif str.startswith(w,"--fps=") {
      fps=_int(str.str_slice(w,6,w.len))
   } elif str.startswith(w,"-") && w!="--" {
      _die("unrecognized arguments: "+w,2)
   } else { positional=positional.append(w) }
   i+=1
}

if positional.len!=2 { _die("usage: render_slides.ny FRAMES VIDEO [--fps N]",2) }
def str folder=to_str(positional[0]),output=to_str(positional[1])
mut list names=[]
for entry in fs.list_dir(folder) {
   def str name=to_str(entry)
   if name.len==13 && str.startswith(name,"frame") && str.endswith(name,".svg") {
      mut bool digits=true
      for k in range(5,9) {
         def c=load8(name,k)
         if c<48 || c>57 { digits=false }
      }
      if digits { names=names.append(name) }
   }
}

names=sorted(names)
mut bool consecutive=names.len>0

if consecutive {
   for k in range(names.len) {
      def str want="frame"+str.pad_start(to_str(k),4,"0")+".svg"
      if to_str(names[k])!=want { consecutive=false }
   }
}

if !consecutive { _die("ValueError: Expected consecutive frames starting at frame0000.svg") }
mut list cmd=["ffmpeg","-v","error","-nostdin","-n","-f","image2pipe","-framerate",to_str(fps),
   "-c:v","png","-i","-","-an","-pix_fmt","yuv420p","-c:v","libvpx-vp9",
   "-row-mt","1","-threads","8","-cpu-used","3","-lossless","1","-b:v","0",output]
def any encoder=io.spawn("ffmpeg",cmd)

if is_int(encoder) { _die("cannot start ffmpeg") }
def any drainer=thread_spawn_call(_drain,[encoder])
for entry in names {
   def str path=ospath.join(folder,to_str(entry))
   def dict converted=sub.run_capture(["rsvg-convert",path],[],nil,false)
   if int(converted.get("code",1))!=0 {
      _=io.shutdown_send(encoder)
      _=thread_join(drainer)
      _=io.close(encoder)
      _die("rsvg-convert failed for "+path)
   }
   def str svg=to_str(converted.get("stdout",""))
   match io.send(encoder,svg) {
      ok(n) -> { _=n }
      err(e) -> {
         _=e
         _=io.shutdown_send(encoder)
         _=thread_join(drainer)
         _=io.close(encoder)
         _die("ffmpeg closed its input")
      }
   }
}

_=io.shutdown_send(encoder)
_=thread_join(drainer)
def any status=io.close(encoder)
mut int code=1

if is_ok(status) { code=int(unwrap(status)) }
if code!=0 { _die("FFmpeg failed") }
