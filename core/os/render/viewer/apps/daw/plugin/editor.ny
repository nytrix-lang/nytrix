;; X11 shell for a VST3 IPlugView. The main thread owns the view, frame and
;; native parent. Detach the view before destroying either the window or DSP.
module core.os.render.viewer.apps.daw.plugin.editor(open,close,poll,focus)
use core
use core.os.render.window.platform.linux.x11 as x11
use core.os.render.window.consts as event
use core.os.render.window.event as input
use core.os.sound.daw.plugin.vst3 as vst
use core.os.render.viewer.apps.daw.plugin.runloop as runloop

fn _query(ptr frame,ptr iid,ptr out) i32 {
   if !out || !iid { return -1 }
   store64(out,0)
   def ptr loop=load64(frame,104)
   if loop && memcmp(iid,ptr_add(loop,8),16)==0 { store64(out,loop) return 0 }
   if memcmp(iid,ptr_add(frame,40),16)!=0 && memcmp(iid,ptr_add(frame,56),16)!=0 { return -1 }
   store64(out,frame)
   0
}

fn _refer(ptr frame) u32 { 1 }

fn _valid(int width,int height) bool {
   width>0 && width<=4096 && height>0 && height<=4096
}

fn _resize(ptr frame,ptr view,ptr rect) i32 {
   if !rect || !view || view!=load64(frame,24) || load32(frame,32)!=0 { return 1 }
   def int w=load32(rect,8)-load32(rect,0)
   def int h=load32(rect,12)-load32(rect,4)
   if !_valid(w,h) { return 2 }
   store32(frame,1,32)
   def ptr display=load64(frame,8)
   def window=load64_h(frame,16)
   def bool sized=x11.set_window_size(display,window,w,h,false)
   def bool applied=sized && vst.resize_view(view,rect)
   if sized { _=x11.flush(display) }
   store32(frame,0,32)
   applied ? 0 : 1
}

fn _frame(dict win,ptr view) ptr {
   ;; IPlugFrame IID, then FUnknown IID in the 64-bit Linux SDK byte order.
   def list<int> ids=[0x36,0x7f,0xaf,0x01,0xaf,0xa9,0x46,0x93,0x8d,0x4d,0xa2,0xa0,0xed,0x08,0x82,0xa3,
      0,0,0,0,0,0,0,0,0xc0,0,0,0,0,0,0,0x46]
   def ptr f=zalloc(112)
   if !f { return 0 }
   store64(f,ptr_add(f,72),0)
   store64_h(f,win.get("display",0),8)
   store64_h(f,win.get("handle",0),16)
   store64(f,view,24)
   for i in range(32) { store8(f,ids[i],40+i) }
   store64(f,_query,72) store64(f,_refer,80) store64(f,_refer,88) store64(f,_resize,96)
   f
}

fn open(ptr instance,str title) dict {
   if !instance || !x11.available() { return {} }
   def ptr view=vst.create_view(instance)
   if !view { return {} }
   mut bool ready=false
   defer { if !ready { vst.release_view(view) } }
   def ptr rect=zalloc(16)
   if !rect { return {} }
   defer { free(rect) }
   if !vst.view_size(view,rect) { return {} }
   def int width=load32(rect,8)-load32(rect,0)
   def int height=load32(rect,12)-load32(rect,4)
   if !_valid(width,height) { return {} }
   def dict win=x11.create_basic_window(title,width,height,80,80,event.WINDOW_NO_RESIZE)
   if !win.get("handle",0) { return {} }
   defer { if !ready { _=x11.destroy_basic_window(win) } }
   def ptr loop=runloop.create()
   if !loop { return {} }
   defer { if !ready { runloop.release(loop) } }
   def ptr frame=_frame(win,view)
   if !frame { return {} }
   defer { if !ready { free(frame) } }
   store64(frame,loop,104)
   def bool framed=vst.view_frame(view,frame)
   defer { if !ready && framed { _=vst.view_frame(view,0) } }
   def ptr native=load64(frame,16)
   if !vst.attach_view(view,native) { return {} }
   ready=true
   {"view":view,"frame":frame,"window":win,"framed":framed,"loop":loop}
}

fn close(dict shell) {
   if shell.len==0 { return }
   def ptr view=shell.get("view",0)
   if !view { return }
   shell["view"]=0
   vst.detach_view(view)
   if shell.get("framed",false) { _=vst.view_frame(view,0) }
   vst.release_view(view)
   runloop.release(shell["loop"])
   _=x11.destroy_basic_window(shell["window"])
   free(shell["frame"])
}

fn focus(dict shell) bool {
   if shell.len==0 { return false }
   shell.get("view",0) && x11.focus_window(shell["window"])
}

fn poll(dict shell) bool {
   if shell.len==0 { return false }
   def ptr view=shell.get("view",0)
   if !view { return false }
   runloop.pump(shell["loop"])
   def result=x11.poll_window_events(shell["window"],32)
   shell["window"]=result[0]
   def list events=result[1]
   for item in events {
      def int kind=input.event_type(item)
      if kind==event.EVENT_QUIT { close(shell) return false }
      if kind==event.EVENT_FOCUS_IN { vst.view_focus(view,true) }
      if kind==event.EVENT_FOCUS_OUT { vst.view_focus(view,false) }
   }
   true
}
