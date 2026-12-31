;; View prepass for the compatibility profile: the fragment-pass twin of the
;; Vulkan geometry pass 2 (lit.frag geometryPass==2). Opaque scene parts are
;; drawn once into a viewport-sized target holding emissive bloom energy in
;; blue (mipmapped, as the Vulkan view texture) and window depth. The lit
;; shader samples it for bloom (glowRadiance) and screen-space bounce.
module core.os.render.backend.gl.screen(configure,wanted,begin_capture,submit,end_capture,keep_radiance,release,energy,set_unit_scale,unit_scale)
use core
use core.os.render.backend.gl.resolve as color_resolve
use core.mem
use core.math (max)
use core.os.render.viewer.graphics.lighting as lighting
use core.os.render.viewer.base.shared (VERTEX_STRIDE)
use core.os.render.viewer.base.diagnostics.dump as profile

;; World units per authored unit (viewer fit/edit scale), the Vulkan
;; scene.params.x: screen radii and reflection steps are authored lengths.
mut f64 _unit=1.0

fn set_unit_scale(f64 scale) { _unit=scale>0.0 ? scale : 1.0 }

fn unit_scale() f64 { _unit }
#linux {
   #link "libGL.so"
   extern "" {
      fn glGenTextures(i32 count,ptr names)
      fn glDeleteTextures(i32 count,ptr names)
      fn glBindTexture(u32 target,u32 texture)
      fn glActiveTexture(u32 unit)
      fn glTexParameteri(u32 target,u32 property,i32 value)
      fn glTexImage2D(u32 target,i32 level,i32 internal,i32 width,i32 height,i32 border,u32 format,u32 typ,ptr data)
      fn glCopyTexSubImage2D(u32 target,i32 level,i32 x,i32 y,i32 sx,i32 sy,i32 w,i32 h)
      fn glGenerateMipmap(u32 target)
      fn glGenFramebuffers(i32 count,ptr names)
      fn glBindFramebuffer(u32 target,u32 buffer)
      fn glDeleteFramebuffers(i32 count,ptr names)
      fn glFramebufferTexture2D(u32 target,u32 slot,u32 kind,u32 texture,i32 level)
      fn glCheckFramebufferStatus(u32 target) u32
      fn glGetIntegerv(u32 key,ptr out)
      fn glDrawBuffer(u32 buffer)
      fn glReadBuffer(u32 buffer)
      fn glPushAttrib(u32 mask)
      fn glPopAttrib()
      fn glPushClientAttrib(u32 mask)
      fn glPopClientAttrib()
      fn glViewport(i32 x,i32 y,i32 w,i32 h)
      fn glColorMask(u8 r,u8 g,u8 b,u8 a)
      fn glDepthMask(u8 enabled)
      fn glDepthFunc(u32 func)
      fn glClearDepth(f64 depth)
      fn glClearColor(f32 r,f32 g,f32 b,f32 a)
      fn glEnable(u32 cap)
      fn glDisable(u32 cap)
      fn glClear(u32 mask)
      fn glColor4f(f32 r,f32 g,f32 b,f32 a)
      fn glMatrixMode(u32 mode)
      fn glPushMatrix()
      fn glPopMatrix()
      fn glUseProgram(u32 program)
      fn glGetUniformLocation(u32 program,ptr name) i32
      fn glUniform1i(i32 loc,i32 value)
      fn glUniform4f(i32 loc,f32 x,f32 y,f32 z,f32 w)
      fn glClientActiveTexture(u32 unit)
      fn glEnableClientState(u32 key)
      fn glDisableClientState(u32 key)
      fn glLoadMatrixf(ptr m)
      fn glBindBuffer(u32 target,u32 buffer)
      fn glVertexPointer(i32 size,u32 typ,i32 stride,ptr data)
      fn vertex_offset(i32 size,u32 typ,i32 stride,handle data) as "glVertexPointer"
      fn glDrawElements(u32 kind,i32 count,u32 typ,ptr indices)
      fn indexed_offset(u32 kind,i32 count,u32 typ,handle indices) as "glDrawElements"
      fn glDrawArrays(u32 kind,i32 first,i32 count)
   }
   def texture2d=0x0DE1,framebuffer=0x8D40,modelview=0x1700
   ;; Texture units clear of the compat shader's other maps (0..8).
   def int VIEW_UNIT=9,DEPTH_UNIT=10,RADIANCE_UNIT=11
   mut ptr storage=0
   mut int color=0,depth=0,radiance=0,fbo=0,width=0,height=0,ox=0,oy=0,shader=0
   mut int view_slot= -1,depth_slot= -1,radiance_slot= -1,rect_slot= -1,info_slot= -1,trace_slot= -1
   mut bool failed=false,captured=false,have_radiance=false
   mut f64 glow=0.0,gain=0.0
   mut bool mirror=false
   fn release() {
      if storage {
         if color { glDeleteTextures(1,storage+64) }
         if depth { glDeleteTextures(1,storage+68) }
         if radiance { glDeleteTextures(1,storage+72) }
         if fbo { glDeleteFramebuffers(1,storage+76) }
         free(storage)
      }
      storage=0 color=0 depth=0 radiance=0 fbo=0 width=0 height=0 shader=0
      failed=false captured=false have_radiance=false
   }
   fn energy(dict m) f64 {
      "Bloom energy of one part, as lit.frag pass 2: clamp((max emissive-1)/2)."
      def any slab=m.get("material_slab",0)
      def ptr p=slab ? __ffi_untag_ptr(slab) : 0
      def int word=p ? load32(p,8) : int(m.get("emissive_u32",0))
      def int alpha=p ? load32(p,24) : int(m.get("alpha_u32",0))
      ;; Rim emission lights only the silhouette and is not a light source.
      if (alpha&4)!=0 { return 0.0 }
      def f64 s=float((word>>24)&255)*(64.0/255.0)/255.0
      def f64 peak=max(float(word&255),max(float((word>>8)&255),float((word>>16)&255)))*s
      def f64 e=(peak-1.0)*0.5
      e<0.0 ? 0.0 : (e>1.0 ? 1.0 : e)
   }
   fn configure(int program) {
      "Bind the uniforms of the lit program; no glow or bounce until a capture."
      if shader!=program {
         shader=program
         view_slot=glGetUniformLocation(program,cstr("viewMap"))
         depth_slot=glGetUniformLocation(program,cstr("viewDepth"))
         radiance_slot=glGetUniformLocation(program,cstr("viewRadiance"))
         rect_slot=glGetUniformLocation(program,cstr("viewRect"))
         info_slot=glGetUniformLocation(program,cstr("viewInfo"))
         trace_slot=glGetUniformLocation(program,cstr("viewTrace"))
         glUniform1i(view_slot,VIEW_UNIT)
         glUniform1i(depth_slot,DEPTH_UNIT)
         glUniform1i(radiance_slot,RADIANCE_UNIT)
      }
      captured=false
      glUniform4f(info_slot,0.0,0.0,0.0,0.0)
      glUniform4f(trace_slot,0.0,0.0,0.0,0.0)
      if profile.env_truthy_cached("NY_GL_VIEW_TRACE") { print("[gl:view] configure") }
   }
   fn wanted() bool {
      "The prepass feeds bloom and the screen bounce, as the Vulkan depth pass."
      if failed || !shader || info_slot<0 || lighting.display!=0 { return false }
      ;; NY_GL_VIEW_PREPASS=0 turns the pass off for A/B captures.
      if !profile.env_toggle_cached("NY_GL_VIEW_PREPASS",true) { return false }
      lighting.trace_contacts() || lighting.bloom>0.0 || lighting.contact>0.0 || lighting.reflections || (lighting.indirect>0.0 && !lighting.sun_blocked)
   }
   fn _texture(ptr slot,int internal,int format,int typ,bool mips) int {
      glGenTextures(1,slot)
      def int id=load32(slot,0)
      glBindTexture(texture2d,id)
      glTexImage2D(texture2d,0,internal,width,height,0,format,typ,0)
      glTexParameteri(texture2d,0x2801,mips ? 0x2703 : 0x2600)
      glTexParameteri(texture2d,0x2800,mips ? 0x2601 : 0x2600)
      glTexParameteri(texture2d,0x2802,0x812F)
      glTexParameteri(texture2d,0x2803,0x812F)
      if internal==0x81A6 { glTexParameteri(texture2d,0x884C,0) }
      if mips { glGenerateMipmap(texture2d) }
      id
   }
   fn _target(int w,int h) bool {
      if w<=0 || h<=0 { return false }
      if fbo && (w!=width || h!=height) {
         glDeleteTextures(1,storage+64) glDeleteTextures(1,storage+68)
         if radiance { glDeleteTextures(1,storage+72) }
         glDeleteFramebuffers(1,storage+76)
         color=0 depth=0 radiance=0 fbo=0 have_radiance=false
      }
      if fbo { glBindFramebuffer(framebuffer,fbo) return true }
      width=w height=h
      glActiveTexture(0x84C0+VIEW_UNIT)
      color=_texture(storage+64,0x8058,0x1908,0x1401,true)
      glActiveTexture(0x84C0+DEPTH_UNIT)
      depth=_texture(storage+68,0x81A6,0x1902,0x1405,false)
      glActiveTexture(0x84C0+RADIANCE_UNIT)
      ;; Mipmapped: rough screen reflections read a blurrier level.
      radiance=_texture(storage+72,0x8058,0x1908,0x1401,true)
      glActiveTexture(0x84C0)
      glGenFramebuffers(1,storage+76)
      fbo=load32(storage,76)
      if !fbo { return false }
      glBindFramebuffer(framebuffer,fbo)
      glFramebufferTexture2D(framebuffer,0x8CE0,texture2d,color,0)
      glFramebufferTexture2D(framebuffer,0x8D00,texture2d,depth,0)
      glDrawBuffer(0x8CE0)
      glReadBuffer(0x8CE0)
      glCheckFramebufferStatus(framebuffer)==0x8CD5
   }
   fn begin_capture() bool {
      if !wanted() { return false }
      if !storage { storage=zalloc(112) }
      if !storage { return false }
      glGetIntegerv(0x0BA2,storage+96)
      def int x=load32(storage,96),y=load32(storage,100),w=load32(storage,104),h=load32(storage,108)
      glGetIntegerv(0x8CA6,storage+80)
      glGetIntegerv(0x8CAA,storage+84)
      glPushAttrib(0x000fffff)
      glPushClientAttrib(2)
      if !_target(w,h) {
         _restore()
         failed=true
         print("[gl] View prepass framebuffer unavailable")
         return false
      }
      ox=x oy=y
      glUseProgram(0)
      glViewport(0,0,w,h)
      glColorMask(1,1,1,1)
      glDepthMask(1)
      glDepthFunc(0x0203)
      glEnable(0x0B71)
      glDisable(0x0B44)
      glDisable(0x0BE2)
      glDisable(0x0C11)
      glDisable(0x0B50)
      glDisable(texture2d)
      glClearColor(0.0,0.0,0.0,1.0)
      glClearDepth(1.0)
      glClear(0x4100)
      glMatrixMode(modelview)
      glPushMatrix()
      for i in range(3) {
         glClientActiveTexture(0x84C0+i)
         glDisableClientState(0x8078)
      }
      glClientActiveTexture(0x84C0)
      glDisableClientState(0x8076)
      glDisableClientState(0x8075)
      glEnableClientState(0x8074)
      true
   }
   fn submit(dict m,ptr model) {
      if !model { return }
      def f64 e=energy(m)
      glColor4f(0.0,0.0,e,1.0)
      def gpu=m.get("gpu_draw",0)
      if is_list(gpu) && gpu.len>=8 && gpu[0] && gpu[2] && int(gpu[5])>0 && !m.get("dynamic_vertices",false) {
         glLoadMatrixf(model)
         glBindBuffer(0x8892,gpu[0])
         glBindBuffer(0x8893,gpu[2])
         vertex_offset(3,0x1406,VERTEX_STRIDE,gpu[1])
         indexed_offset(4,gpu[5],gpu[7] ? 0x1405 : 0x1403,gpu[3])
         return
      }
      def ptr p=__ffi_untag_ptr(m.get("ptr",0))
      def int n=int(m.get("draw_count",m.get("count",0)))
      if !p || n<=0 { return }
      glLoadMatrixf(model)
      glBindBuffer(0x8892,0)
      glBindBuffer(0x8893,0)
      glVertexPointer(3,0x1406,VERTEX_STRIDE,p)
      def ptr ix=__ffi_untag_ptr(m.get("idx_ptr",0))
      def int count=int(m.get("draw_index_count",m.get("index_count",0)))
      if ix && count>0 { glDrawElements(4,count,m.get("index_type_u32",false) ? 0x1405 : 0x1403,ix) }
      else { glDrawArrays(4,0,n) }
   }
   fn _restore() {
      glBindFramebuffer(0x8CA9,load32(storage,80))
      glBindFramebuffer(0x8CA8,load32(storage,84))
      glPopClientAttrib()
      glPopAttrib()
   }
   fn end_capture() {
      glMatrixMode(modelview)
      glPopMatrix()
      glActiveTexture(0x84C0+VIEW_UNIT)
      glBindTexture(texture2d,color)
      glGenerateMipmap(texture2d)
      _restore()
      glActiveTexture(0x84C0+VIEW_UNIT)
      glBindTexture(texture2d,color)
      glActiveTexture(0x84C0+DEPTH_UNIT)
      glBindTexture(texture2d,depth)
      glActiveTexture(0x84C0+RADIANCE_UNIT)
      glBindTexture(texture2d,radiance)
      glActiveTexture(0x84C0)
      glUseProgram(shader)
      captured=true
      ;; NY_GL_BLOOM=0 / NY_GL_BOUNCE=0 / NY_GL_SSR=0 isolate one term for A/B.
      glow=profile.env_toggle_cached("NY_GL_BLOOM",true) ? lighting.bloom : 0.0
      gain=lighting.sun_blocked || !profile.env_toggle_cached("NY_GL_BOUNCE",true) ? 0.0 : lighting.indirect
      glUniform4f(rect_slot,float(ox),float(oy),1.0/float(width),1.0/float(height))
      ;; w=1: the window depth is valid this frame (contact AO reads it).
      glUniform4f(info_slot,glow,have_radiance ? gain : 0.0,lighting.radius*_unit,1.0)
      ;; Screen reflections (lit.frag reflectSceneLinear): on, scene unit scale.
      mirror=lighting.reflections && profile.env_toggle_cached("NY_GL_SSR",true)
      glUniform4f(trace_slot,mirror && have_radiance ? 1.0 : 0.0,_unit,0.0,0.0)
      if profile.env_truthy_cached("NY_GL_VIEW_TRACE") { print("[gl:view] prepass",width,height,glow,gain,have_radiance,_unit) }
   }
   fn keep_radiance() {
      "Copy this frame's lit scene for next frame's bounce gather."
      if profile.env_truthy_cached("NY_GL_VIEW_TRACE") { print("[gl:view] keep",captured,radiance,gain) }
      if !captured || !radiance || (gain<=0.0 && !mirror) { return }
      glActiveTexture(0x84C0+RADIANCE_UNIT)
      glBindTexture(texture2d,radiance)
      color_resolve.copy_color(ox,oy,width,height)
      if mirror { glGenerateMipmap(texture2d) }
      glActiveTexture(0x84C0)
      have_radiance=true
      captured=false
   }
} #else {
   fn configure(int program) {}
   fn wanted() bool { false }
   fn begin_capture() bool { false }
   fn submit(dict m,ptr model) {}
   fn end_capture() {}
   fn keep_radiance() {}
   fn release() {}
   fn energy(dict m) f64 { 0.0 }
}
