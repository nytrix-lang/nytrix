;; Keywords: platform window backend opengl glx os ui input
;; GLX context creation for the X11 window backend.
;; References:
;; - core.os.render.window.platform.opengl
;; - core.os.render.window
;; - core.os.render.window.consts
module core.os.render.window.platform.opengl.glx(create_context, destroy_context, make_current, swap_buffers, swap_interval, get_proc_address, choose_fb_config, get_visual, get_visual_depth)
use core.os.ffi as calls
use core
use core.mem (cstr)

#linux {
   #link "libGL.so"
   #link "libX11.so"
   extern "GL" {
      fn glXChooseFBConfig(ptr display, i32 screen, ptr attrs, ptr count) ptr
      fn glXGetVisualFromFBConfig(ptr display, ptr fbconfig) ptr
      fn glXGetFBConfigAttrib(ptr display, ptr config, i32 attr, ptr value) i32
      fn glXCreateNewContext(ptr display, ptr fbconfig, i32 type, ptr share, i32 direct) ptr
      fn glXDestroyContext(ptr display, ptr ctx) any
      fn glXMakeCurrent(ptr display, u64 win, ptr ctx) i32
      fn glXSwapBuffers(ptr display, u64 win) any
      fn glXGetProcAddress(ptr name) ptr
      fn glXGetProcAddressARB(ptr name) ptr
   }
   extern "X11" {
      fn XFree(ptr data) i32
   }
} #endif

fn _glx_raw(any value) int {
   if __is_int(value) { return __untag(value) }
   value
}

#if comptime { os() == "web" } {
   fn glXChooseFBConfig(any _display, int _screen, any _attrs, any _count) any { 0 }
   fn glXGetVisualFromFBConfig(any _display, any _fbconfig) any { 0 }
   fn glXGetFBConfigAttrib(any _display, any _config, any _attr, any _value) int { 0 }
   fn glXCreateNewContext(any _display, any _fbconfig, int _type, any _share, int _direct) any { 0 }
   fn glXDestroyContext(any _display, any _ctx) any { 0 }
   fn glXMakeCurrent(any _display, any _win, any _ctx) int { 0 }
   fn glXSwapBuffers(any _display, any _win) any { 0 }
   fn glXGetProcAddress(any _name) any { 0 }
   fn glXGetProcAddressARB(any _name) any { 0 }
   fn XFree(any _data) int { 0 }
} #endif
#windows {
   fn glXChooseFBConfig(any _display, int _screen, any _attrs, any _count) any {
      "Runs the glXChooseFBConfig operation."
      0
   }
   fn glXGetVisualFromFBConfig(any _display, any _fbconfig) any {
      "Runs the glXGetVisualFromFBConfig operation."
      0
   }
   fn glXGetFBConfigAttrib(any _display, any _config, any _attr, any _value) int {
      "Runs the glXGetFBConfigAttrib operation."
      0
   }
   fn glXCreateNewContext(any _display, any _fbconfig, int _type, any _share, int _direct) any {
      "Runs the glXCreateNewContext operation."
      0
   }
   fn glXDestroyContext(any _display, any _ctx) any {
      "Runs the glXDestroyContext operation."
      0
   }
   fn glXMakeCurrent(any _display, any _win, any _ctx) int {
      "Runs the glXMakeCurrent operation."
      0
   }
   fn glXSwapBuffers(any _display, any _win) any {
      "Runs the glXSwapBuffers operation."
      0
   }
   fn glXGetProcAddress(any _name) any {
      "Runs the glXGetProcAddress operation."
      0
   }
   fn glXGetProcAddressARB(any _name) any {
      "Runs the glXGetProcAddressARB operation."
      0
   }
} #endif
#macos {
   fn glXChooseFBConfig(any _display, int _screen, any _attrs, any _count) any {
      "Runs the glXChooseFBConfig operation."
      0
   }
   fn glXGetVisualFromFBConfig(any _display, any _fbconfig) any {
      "Runs the glXGetVisualFromFBConfig operation."
      0
   }
   fn glXGetFBConfigAttrib(any _display, any _config, any _attr, any _value) int {
      "Runs the glXGetFBConfigAttrib operation."
      0
   }
   fn glXCreateNewContext(any _display, any _fbconfig, int _type, any _share, int _direct) any {
      "Runs the glXCreateNewContext operation."
      0
   }
   fn glXDestroyContext(any _display, any _ctx) any {
      "Runs the glXDestroyContext operation."
      0
   }
   fn glXMakeCurrent(any _display, any _win, any _ctx) int {
      "Runs the glXMakeCurrent operation."
      0
   }
   fn glXSwapBuffers(any _display, any _win) any {
      "Runs the glXSwapBuffers operation."
      0
   }
   fn glXGetProcAddress(any _name) any {
      "Runs the glXGetProcAddress operation."
      0
   }
   fn glXGetProcAddressARB(any _name) any {
      "Runs the glXGetProcAddressARB operation."
      0
   }
} #endif

fn choose_fb_config(any display, any screen, any attrs=0) any {
   "Runs the choose fb config operation."
   if !display { return 0 }
   def count_ptr = zalloc_or_panic(4, "glx fbconfig count")
   mut final_attrs = []
   if is_list(attrs) && attrs.len > 0 { final_attrs = attrs } else {
      final_attrs = [
         0x8002, 1,
         0x8010, 0x01,
         0x8011, 0x01,
         0x0008, 8,
         0x0009, 8,
         0x000a, 8,
         0x000b, 8,
         0x000c, 24,
         0x000d, 8,
         0x0005, 1
      ]
   }
   def final_attrs_n = final_attrs.len
   def attr_list = zalloc_or_panic((final_attrs_n + 1) * 4, "glx fbconfig attributes")
   mut i = 0
   while i < final_attrs_n {
      store32(attr_list, int(final_attrs.get(i)), i * 4)
      i += 1
   }
   store32(attr_list, 0, final_attrs_n * 4)
   def configs = glXChooseFBConfig(_glx_raw(display), int(screen), _glx_raw(attr_list), _glx_raw(count_ptr))
   def count = load32(count_ptr, 0)
   mut res = 0
   if configs && count > 0 {
      res = load64(configs, 0)
   }
   if configs { XFree(_glx_raw(configs)) }
   free(count_ptr)
   free(attr_list)
   res
}

fn get_visual(any display, any fbconfig) any {
   "Returns the X11 Visual* for a GLX framebuffer config."
   if !fbconfig { return 0 }
   def info = glXGetVisualFromFBConfig(_glx_raw(display), _glx_raw(fbconfig))
   if !info { return 0 }
   def visual = load64(info, 0)
   XFree(_glx_raw(info))
   visual
}

fn get_visual_depth(any display, any fbconfig) int {
   "Returns the X11 visual depth for a GLX framebuffer config."
   if !fbconfig { return 0 }
   def info = glXGetVisualFromFBConfig(_glx_raw(display), _glx_raw(fbconfig))
   if !info { return 0 }
   def depth = load32_h(info, 20)
   XFree(_glx_raw(info))
   depth
}

fn get_fbconfig_attrib(any display, any config, any attr) int {
   "Returns get fbconfig attrib."
   if !display || !config { return 0 }
   def value = malloc(4)
   if !value { return 0 }
   store32(value, 0, 0)
   glXGetFBConfigAttrib(_glx_raw(display), _glx_raw(config), int(attr), _glx_raw(value))
   def res = load32(value, 0)
   free(value)
   res
}

fn create_context(any display, any fbconfig, any share=0, bool direct=true) any {
   "Creates create context."
   if !fbconfig { return 0 }
   glXCreateNewContext(_glx_raw(display), _glx_raw(fbconfig), 0x8014, _glx_raw(share), direct ? 1 : 0)
}

fn destroy_context(any display, any ctx) bool {
   "Destroys destroy context."
   if !ctx { return false }
   glXDestroyContext(_glx_raw(display), _glx_raw(ctx))
   true
}

fn make_current(any display, any win, any ctx) bool {
   "Builds make current."
   glXMakeCurrent(_glx_raw(display), int(win), _glx_raw(ctx)) != 0
}

fn swap_buffers(any display, any win) bool {
   "Runs the swap buffers operation."
   if !win { return false }
   glXSwapBuffers(_glx_raw(display), int(win))
   true
}

fn swap_interval(any interval) bool {
   "Runs the swap interval operation."
   #linux {
      def name_mesa = cstr("glXSwapIntervalMESA")
      def proc_mesa = glXGetProcAddress(_glx_raw(name_mesa))
      if proc_mesa { calls.pointer1(proc_mesa, int(interval)) return true }
      def name_sgi = cstr("glXSwapIntervalSGI")
      def proc_sgi = glXGetProcAddress(_glx_raw(name_sgi))
      if proc_sgi { calls.pointer1(proc_sgi, int(interval)) return true }
   }
   false
}

fn get_proc_address(any name) any {
   "Returns get proc address."
   def proc_name = to_str(name)
   if !startswith(proc_name, "gl") { return 0 }
   def s = cstr(proc_name)
   def addr = glXGetProcAddress(_glx_raw(s))
   if addr { return addr }
   glXGetProcAddressARB(_glx_raw(s))
}

#main {
   assert(get_visual(0, 0) == 0, "glx visual fallback")
   assert(get_fbconfig_attrib(0, 0, 0) == 0, "glx attrib fallback")
   assert(create_context(0, 0) == 0 && !destroy_context(0, 0), "glx context fallback")
   print("✓ core.os.render.window.platform.opengl.glx self-test passed")
}
