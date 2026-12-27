;; Resolve the multisampled back buffer explicitly before consumers read color.
;; Some GLX drivers return one coverage sample from glReadPixels on the window
;; even though GL_SAMPLES is four. A same-size blit performs the actual resolve.
module core.os.render.backend.gl.resolve(initialize,release,begin_read,end_read,copy_color,samples)
use core
use core.mem
use core.os.render.viewer.diagnostics.dump as profile

mut int count=1
fn samples() int { count }

#linux {
   #link "libGL.so"
   extern "" {
      fn glGetIntegerv(u32 key,ptr out)
      fn glGenFramebuffers(i32 n,ptr ids)
      fn glDeleteFramebuffers(i32 n,ptr ids)
      fn glBindFramebuffer(u32 target,u32 id)
      fn glGenRenderbuffers(i32 n,ptr ids)
      fn glDeleteRenderbuffers(i32 n,ptr ids)
      fn glBindRenderbuffer(u32 target,u32 id)
      fn glRenderbufferStorage(u32 target,u32 format,i32 w,i32 h)
      fn glFramebufferRenderbuffer(u32 target,u32 slot,u32 kind,u32 id)
      fn glCheckFramebufferStatus(u32 target) u32
      fn glBlitFramebuffer(i32 x0,i32 y0,i32 x1,i32 y1,i32 u0,i32 v0,i32 u1,i32 v1,u32 mask,u32 filter)
      fn glIsEnabled(u32 key) u8
      fn glEnable(u32 key)
      fn glDisable(u32 key)
      fn glCopyTexSubImage2D(u32 target,i32 level,i32 dx,i32 dy,i32 x,i32 y,i32 w,i32 h)
   }
   def int DRAW=0x8CA9,READ=0x8CA8,BUFFER=0x8D41,SCISSOR=0x0C11
   mut ptr slots=0
   mut int width=0,height=0
   mut bool available=false,reading=false

   fn release() {
      if slots {
         if reading { end_read() }
         if load32(slots,0) { glDeleteFramebuffers(1,slots) }
         if load32(slots,4) { glDeleteRenderbuffers(1,slots+4) }
         free(slots)
      }
      slots=0 width=0 height=0 count=1 available=false
   }

   fn initialize(bool supported) {
      release()
      slots=zalloc(24)
      if !slots { return }
      glGetIntegerv(0x80A9,slots+8)
      def int actual=load32(slots,8)
      if actual>1 { count=actual }
      available=supported && count>1 && profile.env_toggle_cached("NY_GL_RESOLVE",true)
      if profile.env_truthy_cached("NY_GL_CAPTURE_TRACE") { print("[gl:resolve] samples",count,"enabled",available) }
   }

   fn _target(int w,int h) bool {
      if !load32(slots,0) {
         glGenFramebuffers(1,slots)
         glGenRenderbuffers(1,slots+4)
         if !load32(slots,0) || !load32(slots,4) { return false }
      }
      glBindFramebuffer(DRAW,load32(slots,0))
      if w==width && h==height { return true }
      glGetIntegerv(0x8CA7,slots+16)
      glBindRenderbuffer(BUFFER,load32(slots,4))
      glRenderbufferStorage(BUFFER,0x8058,w,h)
      glBindRenderbuffer(BUFFER,load32(slots,16))
      glFramebufferRenderbuffer(DRAW,0x8CE0,BUFFER,load32(slots,4))
      if glCheckFramebufferStatus(DRAW)!=0x8CD5 { return false }
      width=w height=h
      true
   }

   fn begin_read(int x,int y,int w,int h) bool {
      "Bind a resolved read surface at origin zero. Pair a successful call with end_read."
      if !available || reading || w<=0 || h<=0 { return false }
      ;; Nested views and shadow maps own their read target.
      glGetIntegerv(0x8CAA,slots+8)
      if load32(slots,8)!=0 { return false }
      glGetIntegerv(0x8CA6,slots+12)
      if !_target(w,h) {
         glBindFramebuffer(DRAW,load32(slots,12))
         available=false
         return false
      }
      def clipped=glIsEnabled(SCISSOR)!=0
      if clipped { glDisable(SCISSOR) }
      glBlitFramebuffer(x,y,x+w,y+h,0,0,w,h,0x4000,0x2600)
      if clipped { glEnable(SCISSOR) }
      glBindFramebuffer(DRAW,load32(slots,12))
      glBindFramebuffer(READ,load32(slots,0))
      reading=true
      true
   }

   fn end_read() {
      if reading { glBindFramebuffer(READ,0) reading=false }
   }

   fn copy_color(int x,int y,int w,int h) {
      "Copy the resolved viewport to the bound 2D color texture without changing the draw target."
      if begin_read(x,y,w,h) {
         glCopyTexSubImage2D(0x0DE1,0,0,0,0,0,w,h)
         end_read()
      } else { glCopyTexSubImage2D(0x0DE1,0,0,0,x,y,w,h) }
   }
} #else {
   fn initialize(bool supported) {}
   fn release() {}
   fn begin_read(int x,int y,int w,int h) bool { false }
   fn end_read() {}
   fn copy_color(int x,int y,int w,int h) {}
}
