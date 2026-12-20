;; One depth texture for the compatibility profile. Render the live scene
;; parts before camera culling so off-screen occluders still cast shadows.
module core.os.render.backend.gl.shadow(configure,begin_depth,submit,end_depth,release)
use core
use core.math (sqrt,abs,floor)
use core.mem
use core.os.render.viewer.shared (VERTEX_STRIDE)

#linux {
   #link "libGL.so"
   extern "" {
      fn glGenTextures(i32 count,ptr names)
      fn glDeleteTextures(i32 count,ptr names)
      fn glBindTexture(u32 target,u32 texture)
      fn glActiveTexture(u32 unit)
      fn glTexParameteri(u32 target,u32 property,i32 value)
      fn glTexImage2D(u32 target,i32 level,i32 internal,i32 width,i32 height,i32 border,u32 format,u32 typ,ptr data)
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
      fn glEnable(u32 cap)
      fn glDisable(u32 cap)
      fn glClear(u32 mask)
      fn glPolygonOffset(f32 factor,f32 units)
      fn glMatrixMode(u32 mode)
      fn glPushMatrix()
      fn glPopMatrix()
      fn glLoadMatrixf(ptr m)
      fn glUseProgram(u32 program)
      fn glGetUniformLocation(u32 program,ptr name) i32
      fn glUniform1i(i32 loc,i32 value)
      fn glUniformMatrix4fv(i32 loc,i32 count,u8 transpose,ptr data)
      fn glClientActiveTexture(u32 unit)
      fn glEnableClientState(u32 key)
      fn glDisableClientState(u32 key)
      fn glBindBuffer(u32 target,u32 buffer)
      fn glVertexPointer(i32 size,u32 typ,i32 stride,ptr data)
      fn vertex_offset(i32 size,u32 typ,i32 stride,handle data) as "glVertexPointer"
      fn glDrawElements(u32 kind,i32 count,u32 typ,ptr indices)
      fn indexed_offset(u32 kind,i32 count,u32 typ,handle indices) as "glDrawElements"
      fn glDrawArrays(u32 kind,i32 first,i32 count)
   }
   def resolution=2048
   def texture2d=0x0DE1,framebuffer=0x8D40,projection=0x1701,modelview=0x1700
   mut ptr storage=0
   mut int texture=0,fbo=0,shader=0,light= -1
   mut int map_slot= -1,matrix_slot= -1,sun_slot= -1
   mut bool failed=false

   fn release() {
      if storage {
         if texture { glDeleteTextures(1,storage+64) }
         if fbo { glDeleteFramebuffers(1,storage+68) }
         free(storage)
      }
      storage=0 texture=0 fbo=0 shader=0 light= -1 failed=false
   }

   fn configure(int program,int sun,list center,f64 radius,f64 dx,f64 dy,f64 dz) {
      if shader!=program {
         shader=program
         map_slot=glGetUniformLocation(program,cstr("sunMap"))
         matrix_slot=glGetUniformLocation(program,cstr("sunProjection"))
         sun_slot=glGetUniformLocation(program,cstr("shadowLight"))
         glUniform1i(map_slot,3)
      }
      light= -1
      glUniform1i(sun_slot,-1)
      if failed || sun<0 || radius<=0.0 || center.len!=3 { return }
      if !storage { storage=zalloc(80) }
      if !storage { return }
      def f64 len=sqrt(dx*dx+dy*dy+dz*dz)
      if len<0.00001 { return }
      def f64 x=dx/len,y=dy/len,z=dz/len
      ;; Camera-space depth increases away from the light. Snap the other
      ;; two axes to the texel lattice to keep the projection stable on pans.
      def bool pole=abs(y)>0.999
      def f64 inv=1.0/sqrt(pole ? x*x+y*y : x*x+z*z)
      def f64 u=(pole ? -y : z)*inv,v=pole ? x*inv : 0.0,w=pole ? 0.0 : -x*inv
      def rows=[[u,v,w],[y*w-z*v,z*u-x*w,x*v-y*u],[-x,-y,-z]]
      for i in range(3) {
         def f64 scale=1.0/(i==2 ? radius*4.0 : radius)
         mut f64 shift=0.0
         for j in range(3) {
            def f64 a=float(rows[i][j])*scale
            store32_f32(storage,a,16*j+4*i)
            shift-=a*float(center[j])
         }
         if i<2 { shift=float(floor(shift*1024.0+0.5))/1024.0 }
         store32_f32(storage,shift,48+4*i)
      }
      store32_f32(storage,1.0,60)
      light=sun
   }

   fn _target() bool {
      glActiveTexture(0x84C3)
      if !texture {
         glGenTextures(1,storage+64)
         texture=load32(storage,64)
         glBindTexture(texture2d,texture)
         glTexImage2D(texture2d,0,0x81A6,resolution,resolution,0,0x1902,0x1405,0)
         glTexParameteri(texture2d,0x2801,0x2601)
         glTexParameteri(texture2d,0x2800,0x2601)
         glTexParameteri(texture2d,0x2802,0x812F)
         glTexParameteri(texture2d,0x2803,0x812F)
         glTexParameteri(texture2d,0x884C,0x884E)
         glTexParameteri(texture2d,0x884D,0x0203)
         glGenFramebuffers(1,storage+68)
         fbo=load32(storage,68)
         if !fbo { return false }
         glBindFramebuffer(framebuffer,fbo)
         glFramebufferTexture2D(framebuffer,0x8D00,texture2d,texture,0)
         glDrawBuffer(0)
         glReadBuffer(0)
         if glCheckFramebufferStatus(framebuffer)!=0x8CD5 { return false }
      } else { glBindFramebuffer(framebuffer,fbo) }
      glBindTexture(texture2d,0)
      glActiveTexture(0x84C0)
      true
   }

   fn _restore() {
      glBindFramebuffer(0x8CA9,load32(storage,72))
      glBindFramebuffer(0x8CA8,load32(storage,76))
      glPopClientAttrib()
      glPopAttrib()
   }

   fn begin_depth() bool {
      if light<0 || failed { return false }
      glGetIntegerv(0x8CA6,storage+72)
      glGetIntegerv(0x8CAA,storage+76)
      glPushAttrib(0x000fffff)
      glPushClientAttrib(2)
      if !_target() {
         _restore()
         failed=true
         print("[gl] Directional shadow framebuffer unavailable")
         return false
      }
      glUseProgram(0)
      glViewport(0,0,resolution,resolution)
      glColorMask(0,0,0,0)
      glDepthMask(1)
      glDepthFunc(0x0201)
      glEnable(0x0B71)
      glDisable(0x0C11)
      glDisable(0x0B44)
      glDisable(0x0B50)
      glDisable(texture2d)
      glClearDepth(1.0)
      glClear(0x0100)
      glEnable(0x8037)
      glPolygonOffset(1.5,2.0)
      glMatrixMode(projection)
      glPushMatrix()
      glLoadMatrixf(storage)
      glMatrixMode(modelview)
      glPushMatrix()
      for i in range(3) {
         glClientActiveTexture(0x84C0+i)
         glDisableClientState(0x8078)
      }
      glDisableClientState(0x8076)
      glDisableClientState(0x8075)
      glEnableClientState(0x8074)
      true
   }

   fn submit(dict m,ptr model) {
      if !model { return }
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

   fn end_depth() {
      glPopMatrix()
      glMatrixMode(projection)
      glPopMatrix()
      _restore()
      glUseProgram(shader)
      glActiveTexture(0x84C3)
      glBindTexture(texture2d,texture)
      glActiveTexture(0x84C0)
      glUniformMatrix4fv(matrix_slot,1,0,storage)
      glUniform1i(sun_slot,light)
   }
} #else {
   fn configure(int program,int sun,list center,f64 radius,f64 dx,f64 dy,f64 dz) {}
   fn begin_depth() bool { false }
   fn submit(dict m,ptr model) {}
   fn end_depth() {}
   fn release() {}
}
