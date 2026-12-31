;; Deterministic frame dump and recording timeline for real renderer output.
;;
;; Open a hidden/headless surface once, then lock the renderer clock to the
;; timeline you are dumping. Snapshots can seek forwards, backwards or jump
;; straight to the end of an animation; nothing waits for real-time playback.
;;
;; For a display-free run launch the binary with the standard offscreen
;; Vulkan environment:
;;   env -u DISPLAY -u WAYLAND_DISPLAY -u WAYLAND_SOCKET \
;;   NY_UI_BACKEND=none NY_UI_HEADLESS=1 NYTRIX_VK_ALLOW_HEADLESS=1 \
;;   NY_UI_RENDER_FALLBACK=0 <your-capture-binary>
;;
;; Typical loop for an app that draws with gfx.begin_frame/end_frame:
;;   def rec=recorder.open({"dir":"build/shots","width":1600,"height":900,"fps":30.0})
;;   for i in range(90) {
;;      assert(rec.begin_frame(rec,i))
;;      draw_scene()
;;      assert(rec.end_frame(rec,i))
;;   }
;;   rec.close(rec)
;;
;; For fixed-step simulation, call `steps()` to get every simulated timestamp
;; immediately, update the world at that timestamp (and lock the render clock to
;; it), and only snapshot the frames you actually want to keep.
module core.os.render.viewer.film.recorder(open,close,backend_name,lock_at,frame_time,path_for,begin_frame,end_frame,capture_index,capture_at,steps)
use core
use core.common as common
use core.str (lower,pad_start)
use core.os.render as gfx

fn backend_name(any value="vk") str {
   def str name=lower(to_str(value))
   name=="mock" || name=="gl" || name=="opengl" || name=="vk" || name=="vulkan" || name=="auto"
}

fn _backend(value) int {
   def str name=lower(to_str(value))
   if name=="mock" { return gfx.BACKEND_MOCK }
   if name=="gl" || name=="opengl" { return gfx.BACKEND_GL }
   if name=="auto" { return gfx.BACKEND_AUTO }
   gfx.BACKEND_VK
}

fn open(dict options={}) dict {
   "Opens a capture session. Options: width, height, fps, dir, prefix, format, backend (vk/gl/mock/auto), title, msaa, vsync."
   def int width=max(1,int(options.get("width",1280)))
   def int height=max(1,int(options.get("height",720)))
   def f64 fps=float(options.get("fps",30.0))
   assert(fps>0.0,"capture fps must be positive")
   def str dir=to_str(options.get("dir","build/shots"))
   def str prefix=to_str(options.get("prefix","frame"))
   def str format=lower(to_str(options.get("format","png")))
   def str backend=lower(to_str(options.get("backend","vk")))
   assert(backend_name(backend),"unknown capture backend: "+backend)
   _=gfx.set_backend_type(_backend(backend))
   def title=to_str(options.get("title","Nytrix capture"))
   def bool vsync=bool(options.get("vsync",false))
   def int msaa=int(options.get("msaa",1))
   def win=gfx.init_window(width,height,title,0,vsync,false,msaa)
   assert(win,"capture surface: "+gfx.window_error())
   ;; Match the actual surface extent after hidpi/offscreen creation when the
   ;; backend reports one; explicit dimensions remain the fallback.
   def size=gfx.get_framebuffer_size()
   if is_list(size) && size.len>=2 && int(size[0])>0 && int(size[1])>0 {
      width=int(size[0])
      height=int(size[1])
   }
   {
      "win":win,
      "width":width,
      "height":height,
      "fps":fps,
      "dir":dir,
      "prefix":prefix,
      "format":format,
      "backend":gfx.get_active_backend_name(),
      "frame":0,
      "time":0.0,
      "captured":0
   }
}

fn close(dict session) bool {
   "Releases the capture surface and restores the live clock."
   _=gfx.clear_manual_clock()
   _=gfx.shutdown()
   session["captured"]
   true
}

fn lock_at(dict session,f64 seconds,any dt= -1.0) bool {
   "Locks renderer time to an absolute timeline position and optional fixed delta. Subsequent begin_frame calls keep this exact clock."
   def f64 step=float(dt)>=0.0 ? float(dt) : 1.0/float(session.get("fps",30.0))
   session["time"]=max(0.0,seconds)
   gfx.set_manual_clock(session["time"],step)
}

fn frame_time(dict session,int index) f64 {
   "Returns the exact timeline seconds for a zero-based frame index."
   max(0,index) / float(session.get("fps",30.0))
}

fn path_for(dict session,int index) str {
   "Builds the numbered output path for a frame index."
   def str format=to_str(session.get("format","png"))
   def str dir=to_str(session.get("dir","build/shots"))
   def str prefix=to_str(session.get("prefix","frame"))
   dir+"/"+prefix+pad_start(to_str(max(0,index)),4,"0")+"."+format
}

fn begin_frame(dict session,int index,any color=gfx.BLACK) bool {
   "Seeks to frame `index`, locks the clock and begins a cleared render frame."
   _=lock_at(session,frame_time(session,index))
   if !gfx.begin_frame_clear(color) { return false }
   session["frame"]=index
   true
}

fn end_frame(dict session,int index= -1) bool {
   "Ends the current frame and, when `index` is non-negative, writes its PNG snapshot."
   if !gfx.end_frame() { return false }
   if index<0 { return true }
   def str file=path_for(session,index)
   if !gfx.snapshot(file) { return false }
   session["captured"]=int(session.get("captured",0))+1
   true
}

fn _lock_frame(dict session,int index) bool {
   _=lock_at(session,frame_time(session,index))
   session["frame"]=index
}

fn capture_index(dict session,int index) bool {
   "Locks the clock to frame `index` and snapshots the current framebuffer to its numbered file. The caller draws the frame before calling this."
   if !_lock_frame(session,index) { return false }
   def str file=path_for(session,index)
   if !gfx.snapshot(file) { return false }
   session["captured"]=int(session.get("captured",0))+1
   true
}

fn capture_at(dict session,f64 seconds,str filename="") bool {
   "Seeks to `seconds`, snapshots the current framebuffer, and returns whether the image was written."
   _=lock_at(session,seconds)
   def str file=filename.len>0 ? filename : path_for(session,int(session.get("frame",0)))
   if !gfx.snapshot(file) { return false }
   session["captured"]=int(session.get("captured",0))+1
   true
}

fn steps(f64 start_sec,f64 duration_sec,f64 dt=1.0/60.0) list {
   "Returns absolute timestamps for a fixed-step interval, computed instantly. Useful to advance a simulation independently of how many frames are dumped."
   assert(dt>0.0,"step must be positive")
   mut list out=[]
   mut f64 t=max(0.0,start_sec)
   def f64 end=t+max(0.0,duration_sec)
   while t<end-1.0e-9 {
      out=out.append(t)
      t+=dt
   }
   out
}
