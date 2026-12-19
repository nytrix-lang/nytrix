;; Keywords: platform window backend cocoa macos joystick os ui input
;; Cocoa native window backend for macOS windows, input, monitors, and clipboard.
;; References:
;; - core.os.render.window.platform
;; - core.os.render.window
;; - core.os.render.window.consts
module core.os.render.window.platform.cocoa(available, get_backend_name, get_class, get_selector, shared_application, create_autorelease_pool, drain_autorelease_pool, set_activation_policy_regular, finish_launching, activate_ignoring_other_apps, install_app_delegate, get_monitors, get_primary_monitor, get_monitor_pos, get_monitor_workarea, get_monitor_physical_size, get_monitor_content_scale, get_monitor_name, get_video_mode, get_video_modes, get_gamma_ramp, set_gamma_ramp, current_event, next_event, wait_events, send_event, update_windows, run_app, stop_app, request_user_attention, post_event, get_window_monitor, set_window_monitor, get_key_state, get_mouse_button_state, get_key_name, get_cursor_pos, set_cursor_pos, create_cursor, create_standard_cursor, destroy_cursor, set_cursor, set_window_title, get_window_attrib, set_window_opacity, set_window_resizable, set_window_decorated, set_window_floating, set_window_icon, get_pos, set_pos, get_size, set_size, get_framebuffer_size, get_window_content_scale, create_basic_window, destroy_basic_window, poll_window_events, show_window, hide_window, iconify_window, restore_window, maximize_window, vulkan_supported, vulkan_required_extensions, focus_window, start_window_move, start_file_drag, text_input_enable, text_input_disable, text_input_state, set_clipboard, get_clipboard, set_input_mode, create_surface, objc_msgSend, objc_msgSend_ptr, objc_msgSend_ptr_ptr, objc_msgSend_ptr_i64, get_cocoa_window, get_cocoa_monitor, get_cocoa_view, touch_count, touch_pos, touch_active, touch_id, native_accessibility_supported, set_accessibility_tree, take_accessibility_actions, objc_msgSend_bool)
use core
use core.mem (cstr)
use core.str as str
use core.common as common
use core.os.ffi as ffi
use core.os.render.window.consts
use core.os.render.window.platform.api as backend_api
use core.os.render.backend.vk.vulkan (vk_create_metal_surface_ext)

fn _handle_from(any v) any {
   if is_dict(v) { return v.get("handle", 0) }
   v
}

def NSApplicationActivationPolicyRegular = 0
def NSEventMaskAny = 0xffffffffffffffff
def NSEventModifierFlagCapsLock = 0x10000
def NSEventModifierFlagShift    = 0x20000
def NSEventModifierFlagControl  = 0x40000
def NSEventModifierFlagOption   = 0x80000
def NSEventModifierFlagCommand  = 0x100000
def NSWindowStyleMaskBorderless = 0
def NSWindowStyleMaskTitled = 1
def NSWindowStyleMaskClosable = 2
def NSWindowStyleMaskMiniaturizable = 4
def NSWindowStyleMaskResizable = 8
def NSWindowStyleMaskUnifiedTitleAndToolbar = 4096
def NSWindowStyleMaskFullScreen = 16384
def NSWindowStyleMaskFullSizeContentView = 32768
def NSNormalWindowLevel = 0
def NSFloatingWindowLevel = 3
def NSMainMenuWindowLevel = 24
def NSBitmapFormatAlphaNonpremultiplied = 2

;; NSRect is a four-double aggregate, not four scalar parameters. In
;; particular the x86-64 Darwin ABI passes it in memory.
@repr(c)
struct CocoaRect {
   f64 x,
   f64 y,
   f64 width,
   f64 height
}

fn available() bool {
   "Runs the available operation."
   #macos { return true } #else { return false } #endif
}

fn get_backend_name() str {
   "Returns get backend name."
   return "cocoa"
}

mut _cocoa_frameworks_loaded = false

fn _load_cocoa_frameworks() bool {
   if _cocoa_frameworks_loaded { return true }
   #macos {
      def flags = ffi.RTLD_NOW() | ffi.RTLD_GLOBAL()
      ffi.dlopen("/System/Library/Frameworks/AppKit.framework/AppKit", flags)
      ffi.dlopen("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics", flags)
      ffi.dlopen("/System/Library/Frameworks/ApplicationServices.framework/ApplicationServices", flags)
      ffi.dlopen("/System/Library/Frameworks/QuartzCore.framework/QuartzCore", flags)
   }
   _cocoa_frameworks_loaded = true
   true
}

#macos {
   #link "-framework AppKit"
   #link "-framework CoreGraphics"
   #link "-framework ApplicationServices"
   #link "-framework CoreFoundation"
   #link "-framework QuartzCore"
   #link "objc"
   #include <objc/objc.h>
   #include <objc/objc-runtime.h>
   #include <AppKit/AppKit.h>
   #include <ApplicationServices/ApplicationServices.h>
   #include "touch.h"
   extern {
      fn _objc_msgSend(ptr target, ptr op) ptr as "objc_msgSend"
      fn _objc_msgSend_bool(ptr target, ptr op) bool as "objc_msgSend"
      fn _objc_msgSend_ptr(ptr target, ptr op, ptr arg) ptr as "objc_msgSend"
      fn _objc_msgSend_ptr_ptr(ptr target, ptr op, ptr a1, ptr a2) ptr as "objc_msgSend"
      fn _objc_msgSend_ptr_ptr_ptr(ptr target, ptr op, ptr a1, ptr a2, ptr a3) ptr as "objc_msgSend"
      fn _objc_msgSend_ptr_u64_ptr_ptr_i64(ptr target, ptr op, u64 a1, ptr a2, ptr a3, i64 a4) ptr as "objc_msgSend"
      fn _objc_msgSend_ptr_i64(ptr target, ptr op, i64 a1, i64 a2) ptr as "objc_msgSend"
      fn _objc_msgSend_ptr_i64_arg(ptr target, ptr op, i64 arg) ptr as "objc_msgSend"
      fn _objc_msgSend_sel(ptr target, ptr op, ptr arg) ptr as "objc_msgSend"
      fn _objc_msgSend_f64(ptr target, ptr op) f64 as "objc_msgSend"
      fn _objc_msgSend_arg_f64(ptr target, ptr op, f64 arg) ptr as "objc_msgSend"
      fn _objc_msgSend_size(ptr target, ptr op, f64 w, f64 h) ptr as "objc_msgSend"
      fn _objc_msgSend_ptr_point(ptr target, ptr op, ptr arg, f64 x, f64 y) ptr as "objc_msgSend"
      fn _objc_msgSend_rect_ptr(ptr target, ptr op, CocoaRect rect, ptr arg) ptr as "objc_msgSend"
      fn _objc_msgSend_rect_display(ptr target, ptr op, CocoaRect rect, i8 display) as "objc_msgSend"
      fn _objc_msgSend_bitmap_init(ptr target, ptr op, ptr planes, i64 pixels_wide, i64 pixels_high, i64 bits_per_sample, i64 samples_per_pixel, i8 has_alpha, i8 is_planar, ptr color_space_name, u64 bitmap_format, i64 bytes_per_row, i64 bits_per_pixel) ptr as "objc_msgSend"
      fn _objc_msgSend_rect_u64_i64_i8(ptr target, ptr op, CocoaRect rect, u64 style, i64 backing, i8 do_defer) ptr as "objc_msgSend"
      fn _objc_msgSend_rect(ptr target, ptr op, f64 x, f64 y, f64 w, f64 h) ptr as "objc_msgSend"
      fn _objc_msgSend_rect_ptr_ptr(ptr target, ptr op, f64 x, f64 y, f64 w, f64 h, ptr a1, ptr a2) ptr as "objc_msgSend"
      fn _objc_msgSend_i64(ptr target, ptr op) i64 as "objc_msgSend"
      fn _objc_msgSend_i64_arg(ptr target, ptr op, i64 arg) i64 as "objc_msgSend"
      fn _objc_msgSend_i64_sel(ptr target, ptr op, ptr arg) i64 as "objc_msgSend"
      fn _objc_msgSend_u64(ptr target, ptr op) u64 as "objc_msgSend"
      fn _objc_msgSend_buf(ptr target, ptr op, ptr buf) as "objc_msgSend"
      fn _objc_msgSend_buf_index(ptr target, ptr op, ptr buf, i64 index) as "objc_msgSend"
      fn _objc_msgSendSuper_ptr(ptr super_info, ptr op, ptr arg) ptr as "objc_msgSendSuper"
      fn _ny_class_addMethod_imp(ptr cls, ptr name, ptr imp, ptr types) bool as "class_addMethod"
      fn _ny_class_getMethodImplementation(ptr cls, ptr name) ptr as "class_getMethodImplementation"
      fn _ny_objc_getProtocol(ptr name) ptr as "objc_getProtocol"
      fn _ny_class_addProtocol(ptr cls, ptr protocol) bool as "class_addProtocol"
      fn _objc_msgSendSuper_noargs(ptr super_info, ptr op) ptr as "objc_msgSendSuper"
      fn _objc_msgSendSuper_ptr_u64_u64(ptr super_info, ptr op, ptr object, u64 a1, u64 a2) ptr as "objc_msgSendSuper"
      fn _objc_msgSendSuper_ptr_u64_u64_u64_u64(ptr super_info, ptr op, ptr object, u64 a1, u64 a2, u64 a3, u64 a4) ptr as "objc_msgSendSuper"
      fn _ny_objc_getClass(ptr name) ptr as "objc_getClass"
      fn _ny_sel_registerName(ptr name) ptr as "sel_registerName"
      fn _ny_objc_allocateClassPair(ptr superclass, ptr name, u64 extra_bytes) ptr as "objc_allocateClassPair"
      fn _ny_class_addMethod(ptr cls, ptr name, fnptr imp, ptr types) bool as "class_addMethod"
      fn _ny_objc_registerClassPair(ptr cls) any as "objc_registerClassPair"
      fn _ny_cocoa_touch_normalized_x(ptr touch) f64
      fn _ny_cocoa_touch_normalized_y(ptr touch) f64
      fn CGAssociateMouseAndMouseCursorPosition(any connected) any
      fn CGDisplayCopyAllDisplayModes(any display_id, any options) any
      fn CGDisplayCopyDisplayMode(any display_id) any
      fn CGDisplayGammaTableCapacity(any display_id) int
      fn CGDisplayModeGetHeight(any mode) int
      fn CGDisplayModeGetRefreshRate(any mode) int
      fn CGDisplayModeGetWidth(any mode) int
      fn CGDisplayModeRelease(any mode) any
      fn CGDisplaySetDisplayMode(any display_id, any mode, any options) int
      fn CGDisplayUnitNumber(any display_id) int
      fn CGGetActiveDisplayList(u32 max_displays, ptr ids, ptr count) int
      fn CGGetDisplayTransferByTable(any display_id, any capacity, any red, any green, any blue, any count) int
      fn CGSetDisplayTransferByTable(any display_id, any size, any red, any green, any blue) int
      fn CGWarpMouseCursorPosition(any x, any y) any
      fn CFArrayGetCount(any arr) int
      fn CFArrayGetValueAtIndex(any arr, int index) any
      fn CFRelease(any obj) any
      fn NSAccessibilityPostNotification(any element, any notification) any
   }
} #else {
   "Runs the CFRelease operation."
   fn _ny_objc_getClass(ptr _name) ptr { 0 }
   fn _ny_sel_registerName(ptr _name) ptr { 0 }
   fn _ny_objc_allocateClassPair(ptr _superclass, ptr _name, u64 _extra_bytes) ptr { 0 }
   fn _ny_class_addMethod(ptr _cls, ptr _name, fnptr _imp, ptr _types) bool { false }
   fn _ny_objc_registerClassPair(ptr _cls) any { 0 }
   fn _ny_cocoa_touch_normalized_x(ptr _touch) f64 { 0.0 }
   fn _ny_cocoa_touch_normalized_y(ptr _touch) f64 { 0.0 }
   fn _objc_msgSend_rect(ptr _target, ptr _op, f64 _x, f64 _y, f64 _w, f64 _h) ptr { 0 }
   fn _objc_msgSend_rect_ptr_ptr(ptr _target, ptr _op, f64 _x, f64 _y, f64 _w, f64 _h, ptr _a1, ptr _a2) ptr { 0 }
   fn _objc_msgSend_bool(ptr _target, ptr _op) bool { false }
   fn NSAccessibilityPostNotification(any _element, any _notification) any { 0 }
   fn _objc_msgSendSuper_noargs(ptr _super_info, ptr _op) ptr { 0 }
   fn _objc_msgSend_u64(ptr _target, ptr _op) u64 { 0 }
   fn _objc_msgSend_buf(ptr _target, ptr _op, ptr _buf) any { 0 }
   fn _objc_msgSend_buf_index(ptr _target, ptr _op, ptr _buf, i64 _index) any { 0 }
   fn _objc_msgSendSuper_ptr(ptr _super_info, ptr _op, ptr _arg) ptr { 0 }
   fn _ny_class_addMethod_imp(ptr _cls, ptr _name, ptr _imp, ptr _types) bool { false }
   fn _ny_class_getMethodImplementation(ptr _cls, ptr _name) ptr { 0 }
   fn _ny_objc_getProtocol(ptr _name) ptr { 0 }
   fn _ny_class_addProtocol(ptr _cls, ptr _protocol) bool { false }
   fn _objc_msgSendSuper_ptr_u64_u64(ptr _super_info, ptr _op, ptr _object, u64 _a1, u64 _a2) ptr { 0 }
   fn _objc_msgSendSuper_ptr_u64_u64_u64_u64(ptr _super_info, ptr _op, ptr _object, u64 _a1, u64 _a2, u64 _a3, u64 _a4) ptr { 0 }
   fn CGAssociateMouseAndMouseCursorPosition(any _connected) any {
      "Runs the CGAssociateMouseAndMouseCursorPosition operation."
      0
   }
   fn CGDisplayCopyAllDisplayModes(any _display_id, any _options) any {
      "Runs the CGDisplayCopyAllDisplayModes operation."
      0
   }
   fn CGDisplayCopyDisplayMode(any _display_id) any {
      "Runs the CGDisplayCopyDisplayMode operation."
      0
   }
   fn CGDisplayGammaTableCapacity(any _display_id) int {
      "Runs the CGDisplayGammaTableCapacity operation."
      0
   }
   fn CGDisplayModeGetHeight(any _mode) int {
      "Runs the CGDisplayModeGetHeight operation."
      0
   }
   fn CGDisplayModeGetRefreshRate(any _mode) int {
      "Runs the CGDisplayModeGetRefreshRate operation."
      0
   }
   fn CGDisplayModeGetWidth(any _mode) int {
      "Runs the CGDisplayModeGetWidth operation."
      0
   }
   fn CGDisplayModeRelease(any _mode) any {
      "Runs the CGDisplayModeRelease operation."
      0
   }
   fn CGDisplaySetDisplayMode(any _display_id, any _mode, any _options) int {
      "Runs the CGDisplaySetDisplayMode operation."
      1
   }
   fn CGDisplayUnitNumber(any _display_id) int {
      "Runs the CGDisplayUnitNumber operation."
      0
   }
   fn CGGetActiveDisplayList(u32 _max_displays, ptr _ids, ptr _count) int {
      "Runs the CGGetActiveDisplayList operation."
      1
   }
   fn CGGetDisplayTransferByTable(any _display_id, any _capacity, any _red, any _green, any _blue, any _count) int {
      "Runs the CGGetDisplayTransferByTable operation."
      1
   }
   fn CGSetDisplayTransferByTable(any _display_id, any _size, any _red, any _green, any _blue) int {
      "Runs the CGSetDisplayTransferByTable operation."
      1
   }
   fn CGWarpMouseCursorPosition(any _x, any _y) any {
      "Runs the CGWarpMouseCursorPosition operation."
      0
   }
   fn CFArrayGetCount(any _arr) int {
      "Runs the CFArrayGetCount operation."
      0
   }
   fn CFArrayGetValueAtIndex(any _arr, int _index) any {
      "Runs the CFArrayGetValueAtIndex operation."
      0
   }
   fn CFRelease(any _obj) any {
      "Runs the CFRelease operation."
      0
   }
} #endif

fn objc_msgSend(ptr target, ptr op) ptr {
   "Runs the objc msgSend operation."
   #macos { return _objc_msgSend(target, op) }
   0
}

fn objc_msgSend_bool(ptr target, ptr op) bool {
   "Runs objc_msgSend with a BOOL return value."
   #macos { return _objc_msgSend_bool(target, op) }
   false
}

fn objc_msgSend_ptr(ptr target, ptr op, ptr arg=0) ptr {
   "Runs the objc msgSend ptr operation."
   #macos { return _objc_msgSend_ptr(target, op, arg) }
   0
}

fn objc_msgSend_ptr_ptr(ptr target, ptr op, ptr a1=0, ptr a2=0) ptr {
   "Runs the objc msgSend ptr ptr operation."
   #macos { return _objc_msgSend_ptr_ptr(target, op, a1, a2) }
   0
}

fn objc_msgSend_ptr_ptr_ptr(ptr target, ptr op, ptr a1=0, ptr a2=0, ptr a3=0) ptr {
   "Runs the objc msgSend ptr ptr ptr operation."
   #macos { return _objc_msgSend_ptr_ptr_ptr(target, op, a1, a2, a3) }
   0
}

fn objc_msgSend_ptr_u64_ptr_ptr_i64(ptr target, ptr op, u64 a1=0, ptr a2=0, ptr a3=0, i64 a4=0) ptr {
   "Runs the objc msgSend ptr u64 ptr ptr i64 operation."
   #macos { return _objc_msgSend_ptr_u64_ptr_ptr_i64(target, op, a1, a2, a3, a4) }
   0
}

fn objc_msgSend_ptr_i64(ptr target, ptr op, i64 a1=0, i64 a2=0) ptr {
   "Runs the objc msgSend ptr i64 operation."
   #macos { return _objc_msgSend_ptr_i64(target, op, a1, a2) }
   0
}

fn objc_msgSend_ptr_i64_arg(ptr target, ptr op, i64 arg=0) ptr {
   "Runs the objc msgSend ptr i64 arg operation."
   #macos { return _objc_msgSend_ptr_i64_arg(target, op, arg) }
   0
}

fn objc_msgSend_sel(ptr target, ptr op, ptr arg) ptr {
   "Runs the objc msgSend sel operation."
   #macos { return _objc_msgSend_sel(target, op, arg) }
   0
}

fn objc_msgSend_f64(ptr target, ptr op) f64 {
   "Runs the objc msgSend f64 operation."
   #macos { return _objc_msgSend_f64(target, op) }
   0.0
}

fn objc_msgSend_arg_f64(ptr target, ptr op, f64 arg) ptr {
   "Runs the objc msgSend arg f64 operation."
   #macos { return _objc_msgSend_arg_f64(target, op, arg) }
   0
}

fn objc_msgSend_ptr_f64(ptr target, ptr op, any arg) ptr {
   "Runs the objc msgSend ptr f64 operation."
   #macos { return _objc_msgSend_arg_f64(target, op, float(arg)) }
   0
}

fn objc_msgSend_size(any target, any op, any w, any h) any {
   "Runs the objc msgSend size operation."
   #macos { return _objc_msgSend_size(target, op, float(w), float(h)) }
   0
}

fn objc_msgSend_ptr_point(any target, any op, ptr arg=0, any x=0, any y=0) any {
   "Runs the objc msgSend ptr point operation."
   #macos { return _objc_msgSend_ptr_point(target, op, arg, float(x), float(y)) }
   0
}

fn objc_msgSend_bitmap_init(any target, any op, ptr planes, i64 pixels_wide, i64 pixels_high, i64 bits_per_sample, i64 samples_per_pixel, i8 has_alpha, i8 is_planar, ptr color_space_name, u64 bitmap_format, i64 bytes_per_row, i64 bits_per_pixel) any {
   "Runs the objc msgSend bitmap init operation."
   #macos { return _objc_msgSend_bitmap_init(target, op, planes, pixels_wide, pixels_high, bits_per_sample, samples_per_pixel, has_alpha, is_planar, color_space_name, bitmap_format, bytes_per_row, bits_per_pixel) }
   0
}

fn objc_msgSend_rect_u64_i64_i8(any target, any op, any x, any y, any w, any h, u64 style, i64 backing, i8 do_defer) any {
   "Runs the objc msgSend rect u64 i64 i8 operation."
   #macos {
      def rect = malloc(32)
      if !rect { return 0 }
      store_layout(rect, "CocoaRect", float(x), float(y), float(w), float(h))
      def result = _objc_msgSend_rect_u64_i64_i8(target, op, rect, style, backing, do_defer)
      free(rect)
      return result
   }
   0
}

fn objc_msgSend_rect_ptr(any target, any op, any x, any y, any w, any h, ptr arg=0) any {
   "Sends an Objective-C message with an NSRect and object argument."
   #macos {
      def rect = malloc(32)
      if !rect { return 0 }
      store_layout(rect, "CocoaRect", float(x), float(y), float(w), float(h))
      def result = _objc_msgSend_rect_ptr(target, op, rect, arg)
      free(rect)
      return result
   }
   0
}

fn _objc_msgSend_rect_object(any target, any op, any x, any y, any w, any h, any object) any {
   #macos { return objc_msgSend_rect_ptr(target, op, x, y, w, h, object) }
   0
}

fn objc_msgSend_i64(any target, any op) int {
   "Runs the objc msgSend i64 operation."
   #macos { return _objc_msgSend_i64(target, op) }
   0
}

fn objc_msgSend_u64(any target, any op) int { objc_msgSend_i64(target, op) }

fn objc_msgSend_i64_arg(any target, any op, i64 arg) int {
   "Runs the objc msgSend i64 arg operation."
   #macos { return _objc_msgSend_i64_arg(target, op, arg) }
   0
}

fn objc_msgSend_i64_sel(any target, any op, any arg) int {
   "Runs the objc msgSend i64 sel operation."
   #macos { return _objc_msgSend_i64_sel(target, op, arg) }
   0
}

fn _objc_super_info(any receiver, any superclass) ptr {
   def info = zalloc(16)
   if info {
      store64_h(info, receiver, 0)
      store64_h(info, superclass, 8)
   }
   info
}

fn _objc_super_insert(any receiver, any op, any object, u64 location, u64 length) bool {
   def info = _objc_super_info(receiver, get_class("NSTextView"))
   if !info { return false }
   _objc_msgSendSuper_ptr_u64_u64(info, op, object, location, length)
   free(info)
   true
}

fn _objc_super_marked(any receiver, any op, any object, u64 selected_location, u64 selected_length,
   u64 replacement_location, u64 replacement_length) bool {
   def info = _objc_super_info(receiver, get_class("NSTextView"))
   if !info { return false }
   _objc_msgSendSuper_ptr_u64_u64_u64_u64(info, op, object, selected_location, selected_length,
      replacement_location, replacement_length)
   free(info)
   true
}

fn _objc_super_unmark(any receiver, any op) bool {
   def info = _objc_super_info(receiver, get_class("NSTextView"))
   if !info { return false }
   _objc_msgSendSuper_noargs(info, op)
   free(info)
   true
}

fn get_class(str name) ptr {
   "Looks up an Objective-C class by name."
   _load_cocoa_frameworks()
   #macos { return _ny_objc_getClass(cstr(name)) }
   0
}

fn get_selector(str name) ptr {
   "Looks up an Objective-C selector by name."
   #macos { return _ny_sel_registerName(cstr(name)) }
   0
}

fn shared_application() ptr {
   "Returns `[NSApplication sharedApplication]` when AppKit is available."
   if !available() { return 0 }
   def cls = get_class("NSApplication")
   if !cls { return 0 }
   objc_msgSend(cls, get_selector("sharedApplication"))
}

fn create_autorelease_pool() any {
   "Creates a local `NSAutoreleasePool` for native Cocoa work."
   if !available() { return 0 }
   def cls = get_class("NSAutoreleasePool")
   if !cls { return 0 }
   def pool = objc_msgSend(cls, get_selector("alloc"))
   if !pool { return 0 }
   objc_msgSend(pool, get_selector("init"))
}

fn drain_autorelease_pool(any pool) bool {
   "Drains a previously created `NSAutoreleasePool`."
   if !available() || !pool { return false }
   objc_msgSend(pool, get_selector("drain"))
   true
}

fn set_activation_policy_regular() bool {
   "Sets the app activation policy to regular AppKit-window behavior."
   if !available() { return false }
   def app = shared_application()
   if !app { return false }
   objc_msgSend_i64_arg(app, get_selector("setActivationPolicy:"), NSApplicationActivationPolicyRegular) != 0
}

fn _app_delegate_should_terminate(any self, any sel, any sender) int {
   "NSApplicationDelegate applicationShouldTerminate: — broadcasts QUIT to all windows."
   def keys = dict_keys(_windows)
   mut i = 0
   def keys_n = keys.len
   while i < keys_n {
      def w = _windows.get(keys.get(i), 0)
      if is_dict(w) { _push_event(w, 15, 0) }
      i += 1
   }
   1
}

fn _app_delegate_did_finish_launching(any self, any sel, any notification) any {
   "NSApplicationDelegate applicationDidFinishLaunching: — activates the application."
   def app = shared_application()
   if app { objc_msgSend_i64_arg(app, get_selector("activateIgnoringOtherApps:"), 1) }
}

mut _app_delegate_class = 0

fn _create_app_delegate() any {
   "Creates and registers a dynamic NytrixAppDelegate NSApplicationDelegate class."
   if _app_delegate_class { return _app_delegate_class }
   if !available() { return 0 }
   def base = get_class("NSObject")
   def cls = _ny_objc_allocateClassPair(base, cstr("NytrixAppDelegate"), 0)
   if cls {
      _ny_class_addMethod(cls, get_selector("applicationShouldTerminate:"), _app_delegate_should_terminate, cstr("l@:@"))
      _ny_class_addMethod(cls, get_selector("applicationDidFinishLaunching:"), _app_delegate_did_finish_launching, cstr("v@:@"))
      _ny_objc_registerClassPair(cls)
      _app_delegate_class = cls
   }
   cls
}

fn install_app_delegate() bool {
   "Installs a NytrixAppDelegate as the NSApplication delegate if not already set."
   if !available() { return false }
   def app = shared_application()
   if !app { return false }
   def existing = objc_msgSend(app, get_selector("delegate"))
   if existing { return existing != 0 }
   def cls = _create_app_delegate()
   if !cls { return false }
   def delegate = objc_msgSend(objc_msgSend(cls, get_selector("alloc")), get_selector("init"))
   if !delegate { return false }
   objc_msgSend_ptr(app, get_selector("setDelegate:"), delegate)
   true
}

fn finish_launching() bool {
   "Finishes AppKit startup on the shared application."
   if !available() { return false }
   def app = shared_application()
   if !app { return false }
   install_app_delegate()
   objc_msgSend(app, get_selector("finishLaunching"))
   true
}

fn activate_ignoring_other_apps(bool v=true) bool {
   "Activate the current app for Cocoa window presentation."
   if !available() { return false }
   def app = shared_application()
   if !app { return false }
   objc_msgSend_i64_arg(app, get_selector("activateIgnoringOtherApps:"), v ? 1 : 0)
   true
}

fn get_screens() any {
   "Returns the `NSScreen` array."
   if !available() { return 0 }
   def cls = get_class("NSScreen")
   if !cls { return 0 }
   objc_msgSend(cls, get_selector("screens"))
}

fn get_screen_count(any screens=0) int {
   "Returns the number of active Cocoa screens."
   def arr = common.value_or(screens, get_screens())
   if !arr { return 0 }
   int(objc_msgSend_i64(arr, get_selector("count")))
}

fn get_screen_at(int index, any screens=0) any {
   "Returns the screen object at `index`."
   def arr = common.value_or(screens, get_screens())
   if !arr || index < 0 { return 0 }
   objc_msgSend_ptr_i64_arg(arr, get_selector("objectAtIndex:"), index)
}

fn get_screen_name(any screen) str {
   "Returns an `NSScreen` localized name when available."
   if !available() || !screen { return "" }
   def name_obj = objc_msgSend(screen, get_selector("localizedName"))
   if !name_obj { return "" }
   def utf8 = objc_msgSend(name_obj, get_selector("UTF8String"))
   if !utf8 { return "" }
   to_str(utf8)
}

fn get_screen_display_id(any screen) int {
   "Returns the CoreGraphics display id for the given `NSScreen`."
   if !available() || !screen { return 0 }
   def key = objc_msgSend_ptr(get_class("NSString"), get_selector("stringWithUTF8String:"), cstr("NSScreenNumber"))
   if !key { return 0 }
   def desc = objc_msgSend_ptr(screen, get_selector("deviceDescription"))
   if !desc { return 0 }
   def number = objc_msgSend_ptr(desc, get_selector("objectForKey:"), key)
   if !number { return 0 }
   int(objc_msgSend_i64(number, get_selector("unsignedIntValue")))
}

fn get_screen_for_display_id(int display_id, any screens=0) any {
   "Returns the `NSScreen` matching the given CoreGraphics display id."
   def arr = common.value_or(screens, get_screens())
   if !arr { return 0 }
   mut i = 0
   def n = get_screen_count(arr)
   while i < n {
      def screen = get_screen_at(i, arr)
      if screen && get_screen_display_id(screen) == int(display_id) { return screen }
      i += 1
   }
   0
}

fn get_display_unit_number(int display_id) int {
   "Returns the CoreGraphics unit number for a display id."
   if !available() || !display_id { return 0 }
   int(CGDisplayUnitNumber(display_id))
}

fn get_screen_for_unit_number(int unit_number, any screens=0) any {
   "Returns the `NSScreen` matching the given CoreGraphics unit number."
   def arr = common.value_or(screens, get_screens())
   if !arr { return 0 }
   mut i = 0
   def n = get_screen_count(arr)
   while i < n {
      def screen = get_screen_at(i, arr)
      if screen {
         def display_id = get_screen_display_id(screen)
         if display_id && get_display_unit_number(display_id) == int(unit_number) { return screen }
      }
      i += 1
   }
   0
}

fn _rect_dict_from_string(str s) any {
   if !s || s.len == 0 { return false }
   def s_n = s.len
   mut vals = []
   mut tok = str.Builder(32)
   mut i = 0
   while i < s_n {
      def c = load8(s, i)
      def numeric = (c >= 48 && c <= 57) || c == 45 || c == 46 || c == 43
      if numeric { tok = str.builder_append(tok, str.chr(c)) } elif tok.get(1, 0) > 0 {
         vals = vals.append(str.atof(str.builder_to_str(tok)))
         str.builder_free(tok)
         tok = str.Builder(32)
         if vals.len >= 4 {
            str.builder_free(tok)
            break
         }
      }
      i += 1
   }
   if tok.get(1, 0) > 0 && vals.len < 4 { vals = vals.append(str.atof(str.builder_to_str(tok))) }
   str.builder_free(tok)
   if vals.len < 4 { return false }
   return {
      "x": int(vals.get(0, 0.0)),
      "y": int(vals.get(1, 0.0)),
      "width": int(vals.get(2, 0.0)),
      "height": int(vals.get(3, 0.0))
   }
}

fn _screen_rect_for_key(any screen, str key_name) any {
   if !available() || !screen { return false }
   def key = objc_msgSend_ptr(get_class("NSString"), get_selector("stringWithUTF8String:"), cstr(key_name))
   if !key { return false }
   def boxed = objc_msgSend_ptr(screen, get_selector("valueForKey:"), key)
   if !boxed { return false }
   def desc = objc_msgSend(boxed, get_selector("description"))
   if !desc { return false }
   def utf8 = objc_msgSend(desc, get_selector("UTF8String"))
   if !utf8 { return false }
   _rect_dict_from_string(to_str(utf8))
}

fn get_screen_frame(any screen) any {
   "Returns the Cocoa screen frame as `{x,y,width,height}` when available."
   _screen_rect_for_key(screen, "frame")
}

fn get_screen_visible_frame(any screen) any {
   "Returns the Cocoa visible frame/workarea as `{x,y,width,height}` when available."
   _screen_rect_for_key(screen, "visibleFrame")
}

fn get_screen_scale(any screen) f64 {
   "Returns the AppKit backing scale factor for an `NSScreen`."
   if !available() || !screen { return 1.0 }
   def scale = objc_msgSend_f64(screen, get_selector("backingScaleFactor"))
   scale > 0.0 ? scale : 1.0
}

fn get_monitors() list {
   "Returns a list of dictionaries representing active Cocoa monitors."
   def ids = get_active_display_ids()
   mut out = []
   mut i = 0
   def ids_n = ids.len
   while i < ids_n {
      def display_id = ids.get(i, 0)
      mut m = dict(8)
      m = m.set("handle", display_id)
      m = m.set("id", display_id)
      m = m.set("name", "Display " + to_str(display_id))
      out = out.append(m)
      i += 1
   }
   out
}

fn get_primary_monitor() any {
   "Returns the first available Cocoa monitor."
   def ms = get_monitors()
   ms.len > 0 ? ms.get(0) : 0
}

fn get_monitor_name(any monitor) str {
   "Returns the localized name for a Cocoa monitor handle."
   if !monitor { return "Unknown Monitor" }
   def display_id = _handle_from(monitor)
   def screen = get_screen_for_display_id(display_id)
   screen ? get_screen_name(screen) : "Display " + to_str(display_id)
}

fn get_monitor_pos(any monitor) list {
   "Returns the screen position [x, y] of a Cocoa monitor."
   if !monitor { return [0, 0] }
   def display_id = _handle_from(monitor)
   def screen = get_screen_for_display_id(display_id)
   def frame = get_screen_frame(screen)
   frame ? [frame.get("x", 0), frame.get("y", 0)] : [0, 0]
}

fn get_monitor_workarea(any monitor) list {
   "Returns the visible workarea [x, y, w, h] of a Cocoa monitor."
   if !monitor { return [0, 0, 0, 0] }
   def display_id = _handle_from(monitor)
   def screen = get_screen_for_display_id(display_id)
   def frame = get_screen_visible_frame(screen)
   frame ? [frame.get("x", 0), frame.get("y", 0), frame.get("width", 0), frame.get("height", 0)] : [0, 0, 0, 0]
}

fn get_monitor_physical_size(any monitor) list {
   "Returns the approximate physical size [mm_w, mm_h] of a Cocoa monitor."
   if !monitor { return [0, 0] }
   def mode = get_video_mode(monitor)
   if !mode { return [0, 0] }
   def scale = get_monitor_content_scale(monitor)
   def dpi = 96.0 * float(scale.get(0, 1.0))
   if dpi <= 0.0 { return [0, 0] }
   [int(float(mode.get("width", 0)) * 25.4 / dpi),
      int(float(mode.get("height", 0)) * 25.4 / dpi)]
}

fn get_monitor_content_scale(any monitor) list {
   "Returns the backing scale factor(Retina scale) for a Cocoa monitor."
   if !monitor { return [1.0, 1.0] }
   def display_id = _handle_from(monitor)
   def screen = get_screen_for_display_id(display_id)
   def s = screen ? get_screen_scale(screen) : 1.0
   [s, s]
}

fn get_video_mode(any monitor) any {
   "Returns the current video mode for a Cocoa monitor."
   if !monitor { return false }
   def display_id = _handle_from(monitor)
   get_current_video_mode(display_id)
}

fn get_video_modes(any monitor) list {
   "Returns available video modes for a Cocoa monitor."
   if !monitor { return [] }
   def display_id = _handle_from(monitor)
   get_video_modes_native(display_id)
}

fn get_gamma_ramp(any monitor) any {
   "Returns the CoreGraphics gamma ramp for the given monitor."
   if !available() || !is_dict(monitor) { return false }
   def display_id = monitor.get("handle", 0)
   if !display_id { return false }
   def capacity = int(CGDisplayGammaTableCapacity(display_id))
   if capacity <= 0 { return false }
   def red_buf   = zalloc(capacity * 4)
   def green_buf = zalloc(capacity * 4)
   def blue_buf  = zalloc(capacity * 4)
   def count_ptr = zalloc(4)
   if !red_buf || !green_buf || !blue_buf || !count_ptr { free(red_buf, green_buf, blue_buf, count_ptr) return false }
   def ok = CGGetDisplayTransferByTable(display_id, capacity, red_buf, green_buf, blue_buf, count_ptr)
   def actual = load32(count_ptr, 0)
   free(count_ptr)
   if ok != 0 || actual <= 0 { free(red_buf, green_buf, blue_buf) return false }
   mut red, green, blue = [], [], []
   mut i = 0 while i < actual {
      def scale = 65535.0
      red   = red.append(int(load32_f32(red_buf,   i * 4) * scale + 0.5))
      green = green.append(int(load32_f32(green_buf, i * 4) * scale + 0.5))
      blue  = blue.append(int(load32_f32(blue_buf,  i * 4) * scale + 0.5))
      i += 1
   }
   free(red_buf, green_buf, blue_buf)
   return {"size": actual, "red": red, "green": green, "blue": blue}
}

fn set_gamma_ramp(any monitor, any ramp) bool {
   "Applies a gamma ramp to the given monitor via CoreGraphics."
   if !available() || !is_dict(monitor) || !is_dict(ramp) { return false }
   def display_id = monitor.get("handle", 0)
   if !display_id { return false }
   def size = ramp.get("size", 0)
   if size <= 0 { return false }
   def red   = ramp.get("red", [])
   def green = ramp.get("green", [])
   def blue  = ramp.get("blue", [])
   if red.len < size || green.len < size || blue.len < size { return false }
   def red_buf   = zalloc(size * 4)
   def green_buf = zalloc(size * 4)
   def blue_buf  = zalloc(size * 4)
   if !red_buf || !green_buf || !blue_buf { free(red_buf, green_buf, blue_buf) return false }
   def scale = 1.0 / 65535.0
   mut i = 0 while i < size {
      store32_f32(red_buf,   red.get(i) * scale, i * 4)
      store32_f32(green_buf, green.get(i) * scale, i * 4)
      store32_f32(blue_buf,  blue.get(i) * scale, i * 4)
      i += 1
   }
   def ok = CGSetDisplayTransferByTable(display_id, size, red_buf, green_buf, blue_buf) == 0
   free(red_buf, green_buf, blue_buf)
   ok
}

fn focus_window(any win) bool {
   "Makes this Cocoa window the key window."
   if !available() { return false }
   def hwnd = _handle_from(win)
   if !hwnd { return false }
   objc_msgSend_ptr(hwnd, get_selector("makeKeyAndOrderFront:"), 0)
   true
}

fn start_window_move(any win) bool {
   "Starts an AppKit window drag using the initiating per-window left mouse-down event."
   if !available() { return false }
   def hwnd = if is_dict(win) { win.get("handle", 0) } else { win }
   def event = _take_drag_event(hwnd)
   if !event { return false }
   objc_msgSend_ptr(hwnd, get_selector("performWindowDragWithEvent:"), event)
   objc_msgSend(event, get_selector("release"))
   true
}

fn start_file_drag(any win, str uri_list) bool {
   "Starts an AppKit file drag from the current pointer event using text/uri-list entries."
   if !available() || !is_dict(win) || uri_list.len == 0 { return false }
   def hwnd = win.get("handle", 0)
   def view = objc_msgSend_ptr(hwnd, get_selector("contentView"))
   def source = win.get("delegate", 0)
   if !hwnd || !view || !source { return false }
   def event = _take_drag_event(hwnd)
   if !event { return false }
   defer { objc_msgSend(event, get_selector("release")) }
   def pool = create_autorelease_pool()
   def items = objc_msgSend(get_class("NSMutableArray"), get_selector("array"))
   if !items { drain_autorelease_pool(pool) return false }
   mut added = 0
   for line in str.split(uri_list, "\n") {
      def uri = str.strip(to_str(line))
      if uri.len == 0 || str.startswith(uri, "#") { continue }
      def uri_obj = objc_msgSend_ptr(get_class("NSString"), get_selector("stringWithUTF8String:"), cstr(uri))
      def url = objc_msgSend_ptr(get_class("NSURL"), get_selector("URLWithString:"), uri_obj)
      if !url { continue }
      if !objc_msgSend_i64(url, get_selector("isFileURL")) { continue }
      ;; NSURL implements NSPasteboardWriting and publishes the native file URL.
      def item = objc_msgSend_ptr(objc_msgSend(get_class("NSDraggingItem"), get_selector("alloc")),
         get_selector("initWithPasteboardWriter:"), url)
      if !item { continue }
      objc_msgSend_rect_ptr(item, get_selector("setDraggingFrame:contents:"), 0.0, 0.0, 1.0, 1.0, 0)
      objc_msgSend_ptr(items, get_selector("addObject:"), item)
      objc_msgSend(item, get_selector("release"))
      added += 1
   }
   if added == 0 {
      drain_autorelease_pool(pool)
      return false
   }
   def session = objc_msgSend_ptr_ptr_ptr(view, get_selector("beginDraggingSessionWithItems:event:source:"), items, event, source)
   drain_autorelease_pool(pool)
   !!session
}

fn set_clipboard(any win, any s) bool {
   "Sets the Cocoa system clipboard to string `s`."
   if !available() { return false }
   def pool = create_autorelease_pool()
   def pb = objc_msgSend_ptr(get_class("NSPasteboard"), get_selector("generalPasteboard"), 0)
   if !pb {
      drain_autorelease_pool(pool)
      return false
   }
   def str_obj = objc_msgSend_ptr(get_class("NSString"), get_selector("stringWithUTF8String:"), cstr(to_str(s)))
   if !str_obj {
      drain_autorelease_pool(pool)
      return false
   }
   def arr = objc_msgSend_ptr(get_class("NSArray"), get_selector("arrayWithObject:"), str_obj)
   if !arr {
      drain_autorelease_pool(pool)
      return false
   }
   objc_msgSend_i64(pb, get_selector("clearContents"))
   def written = objc_msgSend_i64_sel(pb, get_selector("writeObjects:"), arr) != 0
   drain_autorelease_pool(pool)
   written
}

fn get_clipboard(any win,bool html=false) str {
   "Reads either native text or the HTML pasteboard type."
   if !available() { return "" }
   def pool = create_autorelease_pool()
   def pb = objc_msgSend_ptr(get_class("NSPasteboard"), get_selector("generalPasteboard"), 0)
   def type = objc_msgSend_ptr(get_class("NSString"), get_selector("stringWithUTF8String:"), cstr(html ? "public.html" : "public.utf8-plain-text"))
   def types = objc_msgSend_ptr(get_class("NSArray"), get_selector("arrayWithObject:"), type)
   def best = objc_msgSend_ptr(pb, get_selector("availableTypeFromArray:"), types)
   mut out = ""
   if best {
      def res = objc_msgSend_ptr(pb, get_selector("stringForType:"), best)
      if res {
         def utf8 = objc_msgSend_ptr(res, get_selector("UTF8String"), 0)
         if utf8 { out = to_str(utf8) }
      }
   }
   drain_autorelease_pool(pool)
   out
}

fn set_input_mode(any win, int mode, int value) bool {
   "Sets input modes for a Cocoa window(cursor, sticky keys, etc.)."
   if !available() || !win || !is_dict(win) { return false }
   mut next_win = win
   if mode == CURSOR {
      if value == CURSOR_NORMAL || value == CURSOR_CAPTURED {
         objc_msgSend_ptr(get_class("NSCursor"), get_selector("unhide"), 0)
         CGAssociateMouseAndMouseCursorPosition(1)
      } elif value == CURSOR_HIDDEN {
         objc_msgSend_ptr(get_class("NSCursor"), get_selector("hide"), 0)
         CGAssociateMouseAndMouseCursorPosition(1)
      } elif value == CURSOR_DISABLED {
         objc_msgSend_ptr(get_class("NSCursor"), get_selector("hide"), 0)
         CGAssociateMouseAndMouseCursorPosition(0)
      }
      next_win = next_win.set("cursor_mode", value)
   } elif mode == RAW_MOUSE_MOTION {
      next_win = next_win.set("raw_mouse_motion", value != 0)
   } elif mode == STICKY_KEYS {
      next_win = next_win.set("sticky_keys", !!value)
   } elif mode == STICKY_MOUSE_BUTTONS {
      next_win = next_win.set("sticky_mouse", !!value)
   }
   def hwnd = win.get("handle", 0)
   _windows = _windows.set(hwnd, next_win)
   true
}

fn create_surface(any instance, any win, any allocator, any surface_out) int {
   "Creates a native Vulkan Metal surface for the Cocoa window."
   if !available() { return -1 }
   def hwnd = win.get("handle", 0)
   if !hwnd { return -1 }
   def layer_cls = get_class("CAMetalLayer")
   if !layer_cls { return -1 }
   def layer = objc_msgSend(layer_cls, get_selector("layer"))
   if !layer { return -1 }
   def view = objc_msgSend(hwnd, get_selector("contentView"))
   if !view { return -1 }
   objc_msgSend_ptr_i64(view, get_selector("setWantsLayer:"), 1)
   objc_msgSend_ptr(view, get_selector("setLayer:"), layer)
   def info = malloc(32)
   if !info { return -1 }
   memset(info, 0, 32)
   store32(info, 1000217000, 0)
   store64_h(info, layer, 24)
   def res = vk_create_metal_surface_ext(instance, info, allocator, surface_out)
   free(info)
   res
}

fn get_active_display_ids() list {
   "Returns the active CoreGraphics display ids."
   if !available() { return [] }
   def count_ptr = zalloc(4)
   if !count_ptr { return [] }
   if CGGetActiveDisplayList(0, 0, count_ptr) != 0 {
      free(count_ptr)
      return []
   }
   def n = int(load32(count_ptr, 0))
   if n <= 0 {
      free(count_ptr)
      return []
   }
   def ids_buf = zalloc(n * 4)
   if !ids_buf {
      free(count_ptr)
      return []
   }
   if CGGetActiveDisplayList(n, ids_buf, count_ptr) != 0 {
      free(ids_buf, count_ptr)
      return []
   }
   mut out = []
   mut i = 0
   while i < n {
      out = out.append(load32(ids_buf, i * 4))
      i += 1
   }
   free(ids_buf, count_ptr)
   out
}

fn _cg_mode_to_dict(any mode) any {
   "Converts a `CGDisplayModeRef` to a Ny video-mode dictionary."
   if !mode { return false }
   return {
      "width": int(CGDisplayModeGetWidth(mode)),
      "height": int(CGDisplayModeGetHeight(mode)),
      "refresh_rate": int(CGDisplayModeGetRefreshRate(mode))
   }
}

fn get_current_video_mode(any display_id) any {
   "Returns the current video mode for a CoreGraphics display id."
   if !available() || !display_id { return false }
   def mode = CGDisplayCopyDisplayMode(display_id)
   if !mode { return false }
   def out = _cg_mode_to_dict(mode)
   CGDisplayModeRelease(mode)
   out
}

fn get_video_modes_native(any display_id) list {
   "Returns the advertised video modes for a CoreGraphics display id."
   if !available() || !display_id { return [] }
   def modes = CGDisplayCopyAllDisplayModes(display_id, 0)
   if !modes { return [] }
   mut out = []
   mut i = 0
   def n = int(CFArrayGetCount(modes))
   while i < n {
      def mode = CFArrayGetValueAtIndex(modes, i)
      def item = _cg_mode_to_dict(mode)
      if item { out = out.append(item) }
      i += 1
   }
   CFRelease(modes)
   out
}

fn _find_display_mode(any display_id, int width, int height, int refresh_rate=0) any {
   if !available() || !display_id || width <= 0 || height <= 0 { return 0 }
   def modes = CGDisplayCopyAllDisplayModes(display_id, 0)
   if !modes { return 0 }
   mut found = 0
   mut i = 0
   def n = int(CFArrayGetCount(modes))
   while i < n {
      def mode = CFArrayGetValueAtIndex(modes, i)
      if mode &&
      int(CGDisplayModeGetWidth(mode)) == width &&
      int(CGDisplayModeGetHeight(mode)) == height &&
      (refresh_rate <= 0 || int(CGDisplayModeGetRefreshRate(mode)) == refresh_rate){
         found = mode
         break
      }
      i += 1
   }
   def keep = found ? found : 0
   if !keep { CFRelease(modes) }
   keep ? {"modes": modes, "mode": keep} : 0
}

fn _set_display_mode(any display_id, int width, int height, int refresh_rate=0) any {
   if !available() || !display_id || width <= 0 || height <= 0 { return 0 }
   def mode_match = _find_display_mode(display_id, width, height, refresh_rate)
   if !mode_match { return 0 }
   def modes = mode_match.get("modes", 0)
   def mode = mode_match.get("mode", 0)
   def previous = CGDisplayCopyDisplayMode(display_id)
   def ok = mode && CGDisplaySetDisplayMode(display_id, mode, 0) == 0
   CFRelease(modes)
   if ok { return previous }
   if previous { CGDisplayModeRelease(previous) }
   0
}

fn _restore_display_mode(any win) any {
   if !available() || !is_dict(win) { return win }
   def previous = win.get("previous_mode", 0)
   def display_id = win.get("monitor_display_id", 0)
   if previous && display_id {
      CGDisplaySetDisplayMode(display_id, previous, 0)
      CGDisplayModeRelease(previous)
      win = win.set("previous_mode", 0)
   }
   win
}

fn create_menu(str title="") any {
   "Creates and initializes an `NSMenu`."
   if !available() { return 0 }
   def cls = get_class("NSMenu")
   if !cls { return 0 }
   mut menu = objc_msgSend(cls, get_selector("alloc"))
   if !menu { return 0 }
   menu = objc_msgSend(menu, get_selector("init"))
   if title && is_str(title) && title.len > 0 { objc_msgSend_ptr(menu, get_selector("setTitle:"), objc_msgSend_ptr(get_class("NSString"), get_selector("stringWithUTF8String:"), cstr(title))) }
   menu
}

fn create_menu_item(str title, any action=0, str key_equivalent="") any {
   "Creates and initializes an `NSMenuItem`."
   if !available() { return 0 }
   def cls = get_class("NSMenuItem")
   if !cls { return 0 }
   def item = objc_msgSend(cls, get_selector("alloc"))
   if !item { return 0 }
   def title_obj = objc_msgSend_ptr(get_class("NSString"), get_selector("stringWithUTF8String:"), cstr(to_str(title)))
   def key_obj = objc_msgSend_ptr(get_class("NSString"), get_selector("stringWithUTF8String:"), cstr(to_str(key_equivalent)))
   objc_msgSend_ptr_ptr_ptr(item, get_selector("initWithTitle:action:keyEquivalent:"), title_obj, action, key_obj)
}

fn add_menu_item(any menu, any item) bool {
   "Adds an item to an `NSMenu`."
   if !available() || !menu || !item { return false }
   objc_msgSend_ptr(menu, get_selector("addItem:"), item)
   true
}

fn set_submenu(any menu, any submenu, any item) bool {
   "Assigns a submenu to a parent menu item."
   if !available() || !menu || !submenu || !item { return false }
   objc_msgSend_ptr_ptr(menu, get_selector("setSubmenu:forItem:"), submenu, item)
   true
}

fn set_main_menu(any menu) bool {
   "Sets the shared application's main menu."
   if !available() || !menu { return false }
   def app = shared_application()
   if !app { return false }
   objc_msgSend_ptr(app, get_selector("setMainMenu:"), menu)
   true
}

fn install_default_menu_bar(str app_name="Nytrix") bool {
   "Installs a minimal Cocoa menu bar with a Quit item."
   if !available() { return false }
   def main_menu = create_menu()
   if !main_menu { return false }
   def app_item = create_menu_item("", 0, "")
   if !app_item { return false }
   add_menu_item(main_menu, app_item)
   def app_menu = create_menu(app_name)
   if !app_menu { return false }
   def quit_title = "Quit " + to_str(app_name)
   def quit_item = create_menu_item(quit_title, get_selector("terminate:"), "q")
   if !quit_item { return false }
   add_menu_item(app_menu, quit_item)
   if !set_submenu(main_menu, app_menu, app_item) { return false }
   set_main_menu(main_menu)
}

fn next_event(any timeout=0) any {
   "Pops the next event from the AppKit queue if available."
   if !available() { return 0 }
   def app = shared_application()
   if !app || !is_ptr(app) { return 0 }
   def date = (timeout > 0) ? objc_msgSend_ptr_f64(get_class("NSDate"), get_selector("dateWithTimeIntervalSinceNow:"), float(timeout)) :
   objc_msgSend(get_class("NSDate"), get_selector("distantPast"))
   def ev = objc_msgSend_ptr_u64_ptr_ptr_i64(app, get_selector("nextEventMatchingMask:untilDate:inMode:dequeue:"),
      NSEventMaskAny, date, objc_msgSend_ptr(get_class("NSString"), get_selector("stringWithUTF8String:"), cstr("kCFRunLoopDefaultMode")), 1)
   if ev { return _translate_event(ev) }
   0
}

fn wait_events(int timeout_ms=-1) any {
   "Blocks until an event arrives or the timeout expires."
   def timeout = (timeout_ms < 0) ? 1000000.0 : float(timeout_ms) / 1000.0
   next_event(timeout)
}

fn current_event() any {
   "Returns the current `NSEvent*` from the shared application."
   if !available() { return 0 }
   def app = shared_application()
   if !app || !is_ptr(app) { return 0 }
   objc_msgSend(app, get_selector("currentEvent"))
}

fn send_event(any event) bool {
   "Forwards an AppKit event to `NSApplication`."
   if !available() || !event { return false }
   def app = shared_application()
   if !app { return false }
   objc_msgSend_ptr(app, get_selector("sendEvent:"), event)
   true
}

fn update_windows() bool {
   "Runs `-[NSApplication updateWindows]`."
   if !available() { return false }
   def app = shared_application()
   if !app { return false }
   objc_msgSend(app, get_selector("updateWindows"))
   true
}

fn run_app() bool {
   "Runs the shared AppKit application event loop."
   if !available() { return false }
   def app = shared_application()
   if !app { return false }
   objc_msgSend(app, get_selector("run"))
   true
}

fn stop_app(any sender=0) bool {
   "Stops the shared AppKit application event loop."
   if !available() { return false }
   def app = shared_application()
   if !app { return false }
   objc_msgSend_ptr(app, get_selector("stop:"), sender)
   true
}

fn request_user_attention(int kind=10) int {
   "Requests user attention via AppKit."
   if !available() { return 0 }
   def app = shared_application()
   if !app { return 0 }
   int(objc_msgSend_i64_arg(app, get_selector("requestUserAttention:"), kind))
}

fn post_event(any event, bool at_start=true) bool {
   "Posts an `NSEvent*` back into the AppKit queue."
   if !available() || !event { return false }
   def app = shared_application()
   if !app { return false }
   objc_msgSend_ptr_i64(app, get_selector("postEvent:atStart:"), event, at_start ? 1 : 0)
   true
}

mut _windows = dict(8)
mut _drag_mouse_down_events = dict(8)
mut _pending_events = []
mut _drag_events = dict(8)

fn _release_drag_event(any hwnd) any {
   def event = _drag_events.get(hwnd, 0)
   if event { objc_msgSend(event, get_selector("release")) }
   _drag_events = _drag_events.delete(hwnd)
}

fn _take_drag_event(any hwnd) any {
   ;; The application can request a drag after polling has dispatched the
   ;; mouse-down. Keep that event alive, and never reuse another window's.
   def event = _drag_events.get(hwnd, 0)
   _drag_events = _drag_events.delete(hwnd)
   event
}

mut _known_display_ids = []
mut _displays_initialized = false
mut _touch_identity_ids = dict(8)
mut _touch_next_id = 1

fn _push_event(any win, int typ, any data=0) any {
   if !win { return 0 }
   _pending_events = _pending_events.append([typ, win, win.get("handle", 0), data])
}

fn _cocoa_touch_position(any touch) list {
   "Reads AppKit's NSPoint return through NSInvocation to avoid an ABI-specific objc_msgSend struct call."
   if !touch { return [0.0, 0.0] }
   def selector = get_selector("normalizedPosition")
   def signature = objc_msgSend_ptr(touch, get_selector("methodSignatureForSelector:"), selector)
   if !signature { return [0.0, 0.0] }
   def invocation = objc_msgSend_ptr(get_class("NSInvocation"),
      get_selector("invocationWithMethodSignature:"), signature)
   if !invocation { return [0.0, 0.0] }
   objc_msgSend_ptr(invocation, get_selector("setTarget:"), touch)
   objc_msgSend_sel(invocation, get_selector("setSelector:"), selector)
   objc_msgSend(invocation, get_selector("invoke"))
   def point = malloc(16)
   if !point { return [0.0, 0.0] }
   objc_msgSend_ptr(invocation, get_selector("getReturnValue:"), point)
   def x, y = load64_f64(point, 0), load64_f64(point, 8)
   free(point)
   [x, y]
}

fn _cocoa_touch_apply(any win, int phase, any identity, f64 x, f64 y) any {
   if !is_dict(win) || !identity { return win }
   mut touches = win.get("touch_points", [])
   mut found = -1
   mut idx = 0
   while idx < touches.len {
      if touches.get(idx).get("identity", 0) == identity { found = idx break }
      idx += 1
   }
   if phase == 1 && found < 0 {
      def id = _touch_next_id
      _touch_next_id += 1
      _touch_identity_ids = _touch_identity_ids.set(identity, id)
      touches = touches.append({"identity": identity, "id": id, "x": x, "y": y})
      found = touches.len - 1
   }
   if found < 0 { return win }
   def contact = touches.get(found)
   def id = contact.get("id", 0)
   def event_type = phase == 1 ? EVENT_TOUCH_BEGIN :
   (phase == 2 ? EVENT_TOUCH_MOVE : (phase == 8 ? EVENT_TOUCH_END : EVENT_TOUCH_CANCEL))
   def data = {"id": id, "x": x, "y": y, "space": "device_normalized", "indirect": true}
   _push_event(win, event_type, data)
   if phase == 2 { touches = touches.set(found, contact.set("x", x).set("y", y)) }
   elif phase == 8 || phase == 16 {
      touches = touches.remove(found)
      _touch_identity_ids = _touch_identity_ids.delete(identity)
   }
   win.set("touch_points", touches)
}

fn _cocoa_emit_touches(any self, any event, int wanted_phase) any {
   def hwnd = objc_msgSend_ptr(self, get_selector("window"))
   mut win = _windows.get(hwnd, 0)
   if !is_dict(win) { return 0 }
   def touches = objc_msgSend_ptr(event, get_selector("allTouches"))
   def enumerator = touches ? objc_msgSend_ptr(touches, get_selector("objectEnumerator")) : 0
   if !enumerator { return 0 }
   while true {
      def touch = objc_msgSend_ptr(enumerator, get_selector("nextObject"))
      if !touch { break }
      def phase = int(objc_msgSend_i64(touch, get_selector("phase")))
      if phase != wanted_phase { continue }
      def identity = objc_msgSend_ptr(touch, get_selector("identity"))
      def position = _cocoa_touch_position(touch)
      win = _cocoa_touch_apply(win, phase, identity,
         float(position.get(0, 0.0)), float(position.get(1, 0.0)))
      _windows = _windows.set(hwnd, win)
   }
   0
}

fn _cocoa_touches_began(any self, any sel, any event) any { _cocoa_emit_touches(self, event, 1) }

fn _cocoa_touches_moved(any self, any sel, any event) any { _cocoa_emit_touches(self, event, 2) }

fn _cocoa_touches_ended(any self, any sel, any event) any { _cocoa_emit_touches(self, event, 8) }

fn _cocoa_touches_cancelled(any self, any sel, any event) any { _cocoa_emit_touches(self, event, 16) }
def _COCOA_KEY_MAP = [[0x00, backend_api.KEY_A], [0x01, backend_api.KEY_S], [0x02, backend_api.KEY_D], [0x03, backend_api.KEY_F], [0x04, backend_api.KEY_H], [0x05, backend_api.KEY_G], [0x06, backend_api.KEY_Z], [0x07, backend_api.KEY_X], [0x08, backend_api.KEY_C], [0x09, backend_api.KEY_V], [0x0A, backend_api.KEY_WORLD_1], [0x0B, backend_api.KEY_B], [0x0C, backend_api.KEY_Q], [0x0D, backend_api.KEY_W], [0x0E, backend_api.KEY_E], [0x0F, backend_api.KEY_R], [0x10, backend_api.KEY_Y], [0x11, backend_api.KEY_T], [0x12, backend_api.KEY_1], [0x13, backend_api.KEY_2], [0x14, backend_api.KEY_3], [0x15, backend_api.KEY_4], [0x16, backend_api.KEY_6], [0x17, backend_api.KEY_5], [0x18, backend_api.KEY_EQUAL], [0x19, backend_api.KEY_9], [0x1A, backend_api.KEY_7], [0x1B, backend_api.KEY_MINUS], [0x1C, backend_api.KEY_8], [0x1D, backend_api.KEY_0], [0x1E, backend_api.KEY_RIGHT_BRACKET], [0x1F, backend_api.KEY_O], [0x20, backend_api.KEY_U], [0x21, backend_api.KEY_LEFT_BRACKET], [0x22, backend_api.KEY_I], [0x23, backend_api.KEY_P], [0x24, backend_api.KEY_ENTER], [0x25, backend_api.KEY_L], [0x26, backend_api.KEY_J], [0x27, backend_api.KEY_APOSTROPHE], [0x28, backend_api.KEY_K], [0x29, backend_api.KEY_SEMICOLON], [0x2A, backend_api.KEY_BACKSLASH], [0x2B, backend_api.KEY_COMMA], [0x2C, backend_api.KEY_SLASH], [0x2D, backend_api.KEY_N], [0x2E, backend_api.KEY_M], [0x2F, backend_api.KEY_PERIOD], [0x30, backend_api.KEY_TAB], [0x31, backend_api.KEY_SPACE], [0x32, backend_api.KEY_GRAVE_ACCENT], [0x33, backend_api.KEY_BACKSPACE], [0x35, backend_api.KEY_ESCAPE], [0x36, backend_api.KEY_RIGHT_SUPER], [0x37, backend_api.KEY_LEFT_SUPER], [0x38, backend_api.KEY_LEFT_SHIFT], [0x39, backend_api.KEY_CAPS_LOCK], [0x3A, backend_api.KEY_LEFT_ALT], [0x3B, backend_api.KEY_LEFT_CONTROL], [0x3C, backend_api.KEY_RIGHT_SHIFT], [0x3D, backend_api.KEY_RIGHT_ALT], [0x3E, backend_api.KEY_RIGHT_CONTROL], [0x3F, backend_api.KEY_LEFT_SUPER], [0x40, backend_api.KEY_F17], [0x41, backend_api.KEY_KP_DECIMAL], [0x43, backend_api.KEY_KP_MULTIPLY], [0x45, backend_api.KEY_KP_ADD], [0x47, backend_api.KEY_NUM_LOCK], [0x4B, backend_api.KEY_KP_DIVIDE], [0x4C, backend_api.KEY_KP_ENTER], [0x4E, backend_api.KEY_KP_SUBTRACT], [0x4F, backend_api.KEY_F18], [0x50, backend_api.KEY_F19], [0x51, backend_api.KEY_KP_EQUAL], [0x52, backend_api.KEY_KP_0], [0x53, backend_api.KEY_KP_1], [0x54, backend_api.KEY_KP_2], [0x55, backend_api.KEY_KP_3], [0x56, backend_api.KEY_KP_4], [0x57, backend_api.KEY_KP_5], [0x58, backend_api.KEY_KP_6], [0x59, backend_api.KEY_KP_7], [0x5A, backend_api.KEY_F20], [0x5B, backend_api.KEY_KP_8], [0x5C, backend_api.KEY_KP_9], [0x60, backend_api.KEY_F5], [0x61, backend_api.KEY_F6], [0x62, backend_api.KEY_F7], [0x63, backend_api.KEY_F3], [0x64, backend_api.KEY_F8], [0x65, backend_api.KEY_F9], [0x67, backend_api.KEY_F11], [0x69, backend_api.KEY_PRINT_SCREEN], [0x6A, backend_api.KEY_F16], [0x6B, backend_api.KEY_F14], [0x6D, backend_api.KEY_F10], [0x6E, backend_api.KEY_MENU], [0x6F, backend_api.KEY_F12], [0x71, backend_api.KEY_F15], [0x72, backend_api.KEY_INSERT], [0x73, backend_api.KEY_HOME], [0x74, backend_api.KEY_PAGE_UP], [0x75, backend_api.KEY_DELETE], [0x76, backend_api.KEY_F4], [0x77, backend_api.KEY_END], [0x78, backend_api.KEY_F2], [0x79, backend_api.KEY_PAGE_DOWN], [0x7A, backend_api.KEY_F1], [0x7B, backend_api.KEY_LEFT], [0x7C, backend_api.KEY_RIGHT], [0x7D, backend_api.KEY_DOWN], [0x7E, backend_api.KEY_UP]]
mut any _cocoa_key_dict = nil

fn _cocoa_key_dict_get() dict {
   if is_dict(_cocoa_key_dict) { return _cocoa_key_dict }
   mut d, i = dict(128), 0
   def key_map_n = _COCOA_KEY_MAP.len
   while i < key_map_n {
      def pair = _COCOA_KEY_MAP.get(i)
      d = d.set(pair.get(0), pair.get(1))
      i += 1
   }
   _cocoa_key_dict = d
   d
}

fn _cocoa_translate_keycode(any code) int {
   def key = _cocoa_key_dict_get().get(int(code), 0)
   if key { return key }
   if code >= 0 && code <= 9 { return backend_api.KEY_0 + int(code) }
   0
}

fn _mods_from_flags(any flags) int {
   mut mods = 0
   if band(flags, NSEventModifierFlagShift) != 0 { mods = bor(mods, backend_api.MOD_SHIFT) }
   if band(flags, NSEventModifierFlagControl) != 0 { mods = bor(mods, backend_api.MOD_CONTROL) }
   if band(flags, NSEventModifierFlagOption) != 0 { mods = bor(mods, backend_api.MOD_ALT) }
   if band(flags, NSEventModifierFlagCommand) != 0 { mods = bor(mods, backend_api.MOD_SUPER) }
   if band(flags, NSEventModifierFlagCapsLock) != 0 { mods = bor(mods, backend_api.MOD_CAPS_LOCK) }
   mods
}

fn _push_utf8_char_events(any win, any utf8, int mods=0) any {
   if !utf8 { return 0 }
   mut i = 0
   while true {
      def b0 = load8(utf8, i)
      if b0 == 0 { break }
      mut cp = -1
      mut next = i + 1
      if b0 < 0x80 { cp = b0 } elif band(b0, 0xe0) == 0xc0 && load8(utf8, i + 1) != 0 {
         cp = bor(bshl(band(b0, 0x1f), 6), band(load8(utf8, i + 1), 0x3f))
         next = i + 2
      } elif band(b0, 0xf0) == 0xe0 && load8(utf8, i + 1) != 0 && load8(utf8, i + 2) != 0 {
         cp = bor(bshl(band(b0, 0x0f), 12),
            bor(bshl(band(load8(utf8, i + 1), 0x3f), 6), band(load8(utf8, i + 2), 0x3f)))
         next = i + 3
      } elif band(b0, 0xf8) == 0xf0 && load8(utf8, i + 1) != 0 && load8(utf8, i + 2) != 0 && load8(utf8, i + 3) != 0 {
         cp = bor(bshl(band(b0, 0x07), 18),
            bor(bshl(band(load8(utf8, i + 1), 0x3f), 12),
               bor(bshl(band(load8(utf8, i + 2), 0x3f), 6), band(load8(utf8, i + 3), 0x3f))))
         next = i + 4
      }
      if cp > 0 {
         mut char_data = dict(8)
         char_data = char_data.set("char", cp)
         char_data = char_data.set("mod", mods)
         char_data = char_data.set("mods", mods)
         _push_event(win, EVENT_KEY_CHAR, char_data)
      }
      i = next
   }
}

fn _translate_event(any event) any {
   "Translates a native Cocoa `NSEvent` into a Nytrix event dict."
   if !available() || !event { return 0 }
   def type = int(objc_msgSend_i64(event, get_selector("type")))
   def hwnd = objc_msgSend_ptr(event, get_selector("window"))
   def win = _windows.get(hwnd, 0)
   if !win { return 0 }
   match type {
      1, 3, 25 -> {
         def btn = (type == 1) ? 0 : (type == 3) ? 1 : int(objc_msgSend_i64(event, get_selector("buttonNumber")))
         if type == 1 {
            _release_drag_event(hwnd)
            _drag_events = _drag_events.set(hwnd, objc_msgSend(event, get_selector("retain")))
         }
         mut next_win = win.set(f"mouse_button_{btn}", true)
         _windows = _windows.set(hwnd, next_win)
         return [EVENT_MOUSE_BUTTON_PRESSED, next_win, 0, btn]
      }
      2, 4, 26 -> {
         def btn = (type == 2) ? 0 : (type == 4) ? 1 : int(objc_msgSend_i64(event, get_selector("buttonNumber")))
         if type == 2 { _release_drag_event(hwnd) }
         mut next_win = win.set(f"mouse_button_{btn}", false)
         _windows = _windows.set(hwnd, next_win)
         return [EVENT_MOUSE_BUTTON_RELEASED, next_win, 0, btn]
      }
      5, 6, 7, 27 -> {
         def dx, dy = objc_msgSend_f64(event, get_selector("deltaX")), objc_msgSend_f64(event, get_selector("deltaY"))
         mut mx, my = float(win.get("mouse_x", 0)) + dx, float(win.get("mouse_y", 0)) + dy
         mut next_win = win.set("mouse_x", int(mx))
         next_win = next_win.set("mouse_y", int(my))
         _windows = _windows.set(hwnd, next_win)
         return [EVENT_MOUSE_POS_CHANGED, next_win, 0, [mx, my]]
      }
      10 -> {
         def code = objc_msgSend_i64(event, get_selector("keyCode"))
         def key = _cocoa_translate_keycode(int(code))
         def flags = objc_msgSend_i64(event, get_selector("modifierFlags"))
         def mods = _mods_from_flags(flags)
         def is_repeat = objc_msgSend_i64(event, get_selector("isARepeat")) != 0
         mut next_win = win.set(f"key_{key}", true)
         _windows = _windows.set(hwnd, next_win)
         def data = {
            "key": key,
            "scancode": int(code),
            "action": is_repeat ? backend_api.ACTION_REPEAT : backend_api.ACTION_PRESS,
            "mod": mods,
            "mods": mods
         }
         ;; When the native text client owns input, keyDown: interprets the
         ;; event and supplies marked/committed text. Do not emit raw duplicates.
         if !_text_client_enabled(get_cocoa_view(next_win)) {
            def nsstr = objc_msgSend_ptr(event, get_selector("characters"))
            if nsstr {
               def utf8 = objc_msgSend_ptr(nsstr, get_selector("UTF8String"))
               if utf8 { _push_utf8_char_events(next_win, utf8, mods) }
            }
         }
         return [EVENT_KEY_PRESSED, next_win, 0, data]
      }
      11 -> {
         def code = objc_msgSend_i64(event, get_selector("keyCode"))
         def key = _cocoa_translate_keycode(int(code))
         def flags = objc_msgSend_i64(event, get_selector("modifierFlags"))
         def mods = _mods_from_flags(flags)
         mut next_win = win.set(f"key_{key}", false)
         _windows = _windows.set(hwnd, next_win)
         def data = {
            "key": key,
            "scancode": int(code),
            "action": backend_api.ACTION_RELEASE,
            "mod": mods,
            "mods": mods
         }
         return [EVENT_KEY_RELEASED, next_win, 0, data]
      }
      12 -> {
         def code = objc_msgSend_i64(event, get_selector("keyCode"))
         def key = _cocoa_translate_keycode(int(code))
         if !key { return 0 }
         def flags = objc_msgSend_i64(event, get_selector("modifierFlags"))
         mut modifier_flag = 0
         if key == backend_api.KEY_LEFT_SHIFT || key == backend_api.KEY_RIGHT_SHIFT { modifier_flag = NSEventModifierFlagShift }
         elif key == backend_api.KEY_LEFT_CONTROL || key == backend_api.KEY_RIGHT_CONTROL { modifier_flag = NSEventModifierFlagControl }
         elif key == backend_api.KEY_LEFT_ALT || key == backend_api.KEY_RIGHT_ALT { modifier_flag = NSEventModifierFlagOption }
         elif key == backend_api.KEY_LEFT_SUPER || key == backend_api.KEY_RIGHT_SUPER { modifier_flag = NSEventModifierFlagCommand }
         elif key == backend_api.KEY_CAPS_LOCK { modifier_flag = NSEventModifierFlagCapsLock }
         def pressed = modifier_flag ? (band(flags, modifier_flag) != 0) : false
         def data = {
            "key": key,
            "scancode": int(code),
            "action": pressed ? backend_api.ACTION_PRESS : backend_api.ACTION_RELEASE,
            "mod": _mods_from_flags(flags),
            "mods": _mods_from_flags(flags)
         }
         def kind = pressed ? EVENT_KEY_PRESSED : EVENT_KEY_RELEASED
         mut next_win = _windows.get(hwnd, win)
         next_win = next_win.set(f"key_{key}", pressed)
         _windows = _windows.set(hwnd, next_win)
         return [kind, next_win, 0, data]
      }
      22 -> {
         def dx = objc_msgSend_f64(event, get_selector("scrollingDeltaX"))
         def dy = objc_msgSend_f64(event, get_selector("scrollingDeltaY"))
         def precise = objc_msgSend_i64(event, get_selector("hasPreciseScrollingDeltas"))
         mut sdx, sdy = dx, dy
         if !precise { sdx, sdy = dx * 10.0, dy * 10.0 }
         return [EVENT_MOUSE_SCROLL, win, 0, [sdx, sdy]]
      }
      _ -> { return 0 }
   }
}

fn _find_window_by_handle(any hwnd) any {
   "Looks up a tracked window by its native NSWindow handle."
   if !hwnd { return 0 }
   _windows.get(hwnd, 0)
}

fn _window_delegate_should_close(any self, any sel, any win_obj) bool {
   "NSWindowDelegate windowShouldClose: callback."
   def win = _find_window_by_handle(win_obj)
   if win { _push_event(win, 15, 0) }
   true
}

fn _window_delegate_did_resize(any self, any sel, any notification) any {
   "NSWindowDelegate windowDidResize: callback."
   def hwnd = objc_msgSend_ptr(notification, get_selector("object"))
   def win = _find_window_by_handle(hwnd)
   if !win { return 0 }
   def size = get_size(win)
   def zoomed = objc_msgSend_i64(hwnd, get_selector("isZoomed")) != 0
   def was_zoomed = !!win.get("maximized", false)
   mut next_win = win.set("w", size.get(0, win.get("w", 0)))
   next_win = next_win.set("h", size.get(1, win.get("h", 0)))
   next_win = next_win.set("maximized", zoomed)
   _windows = _windows.set(hwnd, next_win)
   if zoomed != was_zoomed {
      _push_event(next_win, zoomed ? EVENT_WINDOW_MAXIMIZED : EVENT_WINDOW_RESTORED, 0)
   }
   _push_event(next_win, EVENT_WINDOW_RESIZED, size)
}

fn _window_delegate_did_miniaturize(any self, any sel, any notification) any {
   def hwnd = objc_msgSend_ptr(notification, get_selector("object"))
   def win = _find_window_by_handle(hwnd)
   if win { _push_event(win, EVENT_WINDOW_MINIMIZED, 0) }
}

fn _window_delegate_did_deminiaturize(any self, any sel, any notification) any {
   def hwnd = objc_msgSend_ptr(notification, get_selector("object"))
   def win = _find_window_by_handle(hwnd)
   if win { _push_event(win, EVENT_WINDOW_RESTORED, 0) }
}

fn _window_delegate_did_become_key(any self, any sel, any notification) any {
   def hwnd = objc_msgSend_ptr(notification, get_selector("object"))
   def win = _find_window_by_handle(hwnd)
   if win { _push_event(win, EVENT_FOCUS_IN, 0) }
}

fn _window_delegate_did_resign_key(any self, any sel, any notification) any {
   def hwnd = objc_msgSend_ptr(notification, get_selector("object"))
   def win = _find_window_by_handle(hwnd)
   if win {
      _release_drag_event(hwnd)
      text_input_disable(win)
      _drain_text_events(win)
      _push_event(win, EVENT_FOCUS_OUT, 0)
   }
}

fn _window_delegate_did_change_backing(any self, any sel, any notification) any {
   def hwnd = objc_msgSend_ptr(notification, get_selector("object"))
   def win = _find_window_by_handle(hwnd)
   if win {
      def scale = get_window_content_scale(win)
      _push_event(win, EVENT_SCALE_UPDATED, scale)
   }
}

fn _window_delegate_did_move(any self, any sel, any notification) any {
   "NSWindowDelegate windowDidMove: callback — updates win[x/y] and emits EVENT_WINDOW_MOVED."
   def hwnd = objc_msgSend_ptr(notification, get_selector("object"))
   def win = _find_window_by_handle(hwnd)
   if !win { return 0 }
   def frame = _get_nswindow_rect(hwnd, "frame")
   def content = _get_nswindow_rect(hwnd, "contentLayoutRect")
   def nx = frame.get(0) + content.get(0)
   def ny = frame.get(1) + content.get(1)
   mut next_win = win.set("x", nx)
   next_win = next_win.set("y", ny)
   _windows = _windows.set(hwnd, next_win)
   _push_event(next_win, EVENT_WINDOW_MOVED, [nx, ny])
}

fn text_input_enable(any win, any rect=0) bool {
   "Enables the AppKit text responder and updates its caret rectangle."
   if !available() { return false }
   def view = get_cocoa_view(win)
   if !view || !_content_text_client { return false }
   def r = if is_list(rect) && rect.len >= 4 { rect } else { [0, 0, 1, 1] }
   _text_client_enable(view, int(r.get(0, 0)), int(r.get(1, 0)), max(1, int(r.get(2, 1))), max(1, int(r.get(3, 1))))
}

fn _cocoa_text_utf8(any object) any {
   if !object { return ["", 0] }
   def string_sel = get_selector("string")
   mut text_obj = object
   if objc_msgSend_i64_sel(object, get_selector("respondsToSelector:"), string_sel) != 0 {
      def string_value = objc_msgSend_ptr(object, string_sel)
      if string_value { text_obj = string_value }
   }
   def utf8_sel = get_selector("UTF8String")
   if objc_msgSend_i64_sel(text_obj, get_selector("respondsToSelector:"), utf8_sel) == 0 {
      def description = objc_msgSend_ptr(text_obj, get_selector("description"))
      if !description { return ["", 0] }
      text_obj = description
   }
   def cs = objc_msgSend_ptr(text_obj, get_selector("UTF8String"))
   if !cs { return ["", 0] }
   [to_str(cs), cs]
}

fn _cocoa_utf16_cursor_to_utf8(any utf8, str text, any utf16_cursor) int {
   if !utf8 || text.len == 0 { return 0 }
   def limit = max(0, int(utf16_cursor))
   mut byte_i, units = 0, 0
   while byte_i < text.len && units < limit {
      def lead = load8(utf8, byte_i)
      mut step = 1
      if band(lead, 0xe0) == 0xc0 { step = 2 }
      elif band(lead, 0xf0) == 0xe0 { step = 3 }
      elif band(lead, 0xf8) == 0xf0 { step = 4 }
      if byte_i + step > text.len { break }
      byte_i += step
      units += step == 4 ? 2 : 1
   }
   byte_i
}

;; AppKit NSTextInputClient for NytrixContentView.
;;
;; State lives here, keyed by the view address; AppKit calls these methods
;; only on its main thread. Methods whose arguments or results are NSRange or
;; CGRect values are installed with the runtime's forwarding entry point as
;; their IMP: the Objective-C runtime then builds an NSInvocation, which
;; marshals the C ABI (rax:rdx pairs, stret buffers, HFA registers) itself,
;; and hands it to _text_forward_invocation. Every Ny callback below therefore
;; takes and returns plain machine words, identically on x86_64 and arm64.
;; Range and rect values cross the boundary only as byte buffers.
mut _text_clients = dict(4)
mut _text_sels = dict(8)

fn _text_key(ptr view) int { int(view) }

fn _text_state(ptr view) any {
   def state = _text_clients.get(_text_key(view), 0)
   if is_dict(state) { return state }
   0
}

fn _text_save(ptr view, any state) any {
   _text_clients = _text_clients.set(_text_key(view), state)
   state
}

fn _text_new_state() dict {
   {"enabled": false, "marked": "", "marked_units": 0, "sel_loc": 0, "sel_len": 0,
      "caret": [0, 0, 1, 1], "events": []}
}

fn _text_queue(ptr view, any state, int kind, str text, int cursor) any {
   mut events = state.get("events", [])
   if !is_list(events) { events = [] }
   _text_save(view, state.set("events", events.append([kind, text, cursor])))
}

;; Ending a composition publishes an empty preedit, as the Wayland and
;; Windows backends do.
fn _text_clear(ptr view, any state) any {
   if !is_dict(state) || to_str(state.get("marked", "")).len == 0 { return state }
   def cleared = state.set("marked", "").set("marked_units", 0).set("sel_loc", 0).set("sel_len", 0)
   _text_queue(view, cleared, 0, "", -1)
}

;; NSRange is two NSUInteger words. NSNotFound (NSIntegerMax) does not fit a
;; Nytrix integer, so it is written as two little-endian 32-bit halves and
;; recognized by its nonzero high word; real text offsets stay far below 2^31.
fn _text_put_range(ptr buf, int location, int length) ptr {
   if location < 0 {
      store32(buf, 0xffffffff, 0)
      store32(buf, 0x7fffffff, 4)
   } else {
      store32(buf, location, 0)
      store32(buf, 0, 4)
   }
   store32(buf, max(0, length), 8)
   store32(buf, 0, 12)
   buf
}

fn _text_range_location(ptr buf) int {
   if band(load32(buf, 4), 0xffffffff) != 0 { return -1 }
   band(load32(buf, 0), 0x7fffffff)
}

fn _text_range_length(ptr buf) int {
   if band(load32(buf, 12), 0xffffffff) != 0 { return 0x7fffffff }
   band(load32(buf, 8), 0x7fffffff)
}

fn _text_sel_id(str name) int {
   def cached = _text_sels.get(name, 0)
   if cached { return cached }
   def id = int(get_selector(name))
   _text_sels = _text_sels.set(name, id)
   id
}

fn _text_get_argument(ptr inv, ptr slot, int index) any {
   _objc_msgSend_buf_index(inv, get_selector("getArgument:atIndex:"), slot, index)
}

fn _text_set_return(ptr inv, ptr slot) any {
   _objc_msgSend_buf(inv, get_selector("setReturnValue:"), slot)
}

;; Send a CGRect-valued message through NSInvocation so the runtime, not this
;; code, decides between registers and a hidden result buffer. `rect_in`
;; (optional) is argument 2; `with_nil_view` adds a nil view as argument 3.
fn _text_invoke_rect(ptr target, str selector, ptr rect_in, bool with_nil_view, ptr out) bool {
   def sel = get_selector(selector)
   def sig = objc_msgSend_ptr(target, get_selector("methodSignatureForSelector:"), sel)
   if !sig { return false }
   def inv = objc_msgSend_ptr(get_class("NSInvocation"), get_selector("invocationWithMethodSignature:"), sig)
   if !inv { return false }
   objc_msgSend_ptr(inv, get_selector("setTarget:"), target)
   objc_msgSend_ptr(inv, get_selector("setSelector:"), sel)
   if rect_in { _objc_msgSend_buf_index(inv, get_selector("setArgument:atIndex:"), rect_in, 2) }
   if with_nil_view {
      def nil_view = zalloc(8)
      if !nil_view { return false }
      _objc_msgSend_buf_index(inv, get_selector("setArgument:atIndex:"), nil_view, 3)
      free(nil_view)
   }
   objc_msgSend(inv, get_selector("invoke"))
   _objc_msgSend_buf(inv, get_selector("getReturnValue:"), out)
   true
}

fn _text_put_rect(ptr out, any x, any y, any w, any h) ptr {
   store64_f64(out, float(x), 0)
   store64_f64(out, float(y), 8)
   store64_f64(out, float(w), 16)
   store64_f64(out, float(h), 24)
   out
}

;; The caret rectangle is in view coordinates with a top-left origin; AppKit
;; wants screen coordinates for the candidate window.
fn _text_first_rect(ptr self, any state, ptr out) any {
   if !is_dict(state) { return _text_put_rect(out, 0, 0, 0, 0) }
   def caret = state.get("caret", [0, 0, 1, 1])
   def local = zalloc(32)
   def bounds = zalloc(32)
   def base = zalloc(32)
   if !local || !bounds || !base {
      free(local)
      free(bounds)
      free(base)
      return _text_put_rect(out, caret.get(0, 0), caret.get(1, 0), caret.get(2, 1), caret.get(3, 1))
   }
   mut y = float(caret.get(1, 0))
   def h = float(caret.get(3, 1))
   def window = objc_msgSend(self, get_selector("window"))
   if window && _text_invoke_rect(self, "bounds", 0, false, bounds) {
      if band(objc_msgSend_i64(self, get_selector("isFlipped")), 0xff) == 0 {
         y = load64_f64(bounds, 24) - y - h
      }
   }
   _text_put_rect(local, caret.get(0, 0), y, caret.get(2, 1), h)
   if !window ||
   !_text_invoke_rect(self, "convertRect:toView:", local, true, base) ||
   !_text_invoke_rect(window, "convertRectToScreen:", base, false, out) {
      _text_put_rect(out, load64_f64(local, 0), load64_f64(local, 8), load64_f64(local, 16), load64_f64(local, 24))
   }
   free(local)
   free(bounds)
   free(base)
   out
}

fn _text_set_marked(ptr self, ptr inv) any {
   def state = _text_state(self)
   if !is_dict(state) || !state.get("enabled", false) { return 0 }
   def slot = zalloc(16)
   if !slot { return 0 }
   _text_get_argument(inv, slot, 2)
   def value = load64_h(slot, 0)
   _text_get_argument(inv, slot, 3)
   mut location = _text_range_location(slot)
   mut length = _text_range_length(slot)
   free(slot)
   def decoded = _cocoa_text_utf8(value)
   def text, cs = to_str(decoded.get(0, "")), decoded.get(1, 0)
   if !cs || text.len == 0 { return _text_clear(self, state) }
   def units = int(_objc_msgSend_u64(value, get_selector("length")))
   if location > units { location = units }
   if location < 0 { length = 0 } elif length > units - location { length = units - location }
   def cursor = location < 0 ? -1 : _cocoa_utf16_cursor_to_utf8(cs, text, location)
   def next = state.set("marked", text).set("marked_units", units).set("sel_loc", location).set("sel_len", length)
   _text_queue(self, next, 0, text, cursor)
}

;; Returns true when the invocation's selector belongs to the text client.
fn _text_handle_invocation(ptr self, ptr inv) bool {
   def sel = int(objc_msgSend(inv, get_selector("selector")))
   def state = _text_state(self)
   if sel == _text_sel_id("setMarkedText:selectedRange:replacementRange:") {
      _text_set_marked(self, inv)
      return true
   }
   def slot = zalloc(32)
   if !slot { return false }
   mut handled = true
   if sel == _text_sel_id("markedRange") {
      def units = is_dict(state) ? int(state.get("marked_units", 0)) : 0
      _text_set_return(inv, units > 0 ? _text_put_range(slot, 0, units) : _text_put_range(slot, -1, 0))
   } elif sel == _text_sel_id("selectedRange") {
      if is_dict(state) {
         _text_put_range(slot, int(state.get("sel_loc", 0)), int(state.get("sel_len", 0)))
      } else {
         _text_put_range(slot, 0, 0)
      }
      _text_set_return(inv, slot)
   } elif sel == _text_sel_id("attributedSubstringForProposedRange:actualRange:") {
      ;; The core event API has no document snapshot: never claim surrounding text.
      _text_get_argument(inv, slot, 3)
      def actual = load64_h(slot, 0)
      if actual { _text_put_range(actual, -1, 0) }
      store64_i(slot, 0, 0)
      _text_set_return(inv, slot)
   } elif sel == _text_sel_id("characterIndexForPoint:") {
      _text_set_return(inv, _text_put_range(slot, -1, 0))
   } elif sel == _text_sel_id("firstRectForCharacterRange:actualRange:") {
      _text_get_argument(inv, slot, 2)
      def location, length = _text_range_location(slot), _text_range_length(slot)
      _text_get_argument(inv, slot, 3)
      def actual = load64_h(slot, 0)
      if actual { _text_put_range(actual, location, length) }
      _text_set_return(inv, _text_first_rect(self, state, slot))
   } else {
      handled = false
   }
   free(slot)
   handled
}

fn _text_forward_invocation(ptr self, ptr cmd, ptr inv) i64 {
   if inv && _text_handle_invocation(self, inv) { return 0 }
   ;; Not a text-client selector: keep NSView's behavior.
   def info = _objc_super_info(self, get_class("NSView"))
   if info {
      _objc_msgSendSuper_ptr(info, cmd, inv)
      free(info)
   }
   0
}

fn _text_accepts_first_responder(ptr self, ptr cmd) i64 { 1 }

fn _text_has_marked(ptr self, ptr cmd) i64 {
   def state = _text_state(self)
   is_dict(state) && to_str(state.get("marked", "")).len > 0 ? 1 : 0
}

fn _text_unmark(ptr self, ptr cmd) i64 {
   _text_clear(self, _text_state(self))
   0
}

;; insertText:replacementRange: — the trailing NSRange occupies the next two
;; integer argument registers on both ABIs and is not needed here.
fn _text_insert(ptr self, ptr cmd, ptr value) i64 {
   def state = _text_state(self)
   if !is_dict(state) || !state.get("enabled", false) { return 0 }
   def decoded = _cocoa_text_utf8(value)
   def text = to_str(decoded.get(0, ""))
   def cleared = _text_clear(self, state)
   if decoded.get(1, 0) && text.len > 0 { _text_queue(self, cleared, 1, text, -1) }
   0
}

fn _text_valid_attributes(ptr self, ptr cmd) ptr {
   objc_msgSend(get_class("NSArray"), get_selector("array"))
}

;; Key commands are already delivered as Nytrix key events.
fn _text_do_command(ptr self, ptr cmd, ptr selector) i64 { 0 }

fn _text_key_down(ptr self, ptr cmd, ptr event) i64 {
   def state = _text_state(self)
   if !event || !is_dict(state) || !state.get("enabled", false) { return 0 }
   ;; Command (1 << 20) and Control (1 << 18) chords are shortcuts, not text.
   if band(_objc_msgSend_u64(event, get_selector("modifierFlags")), 0x140000) != 0 { return 0 }
   def events = objc_msgSend_ptr(get_class("NSArray"), get_selector("arrayWithObject:"), event)
   if events { objc_msgSend_ptr(self, get_selector("interpretKeyEvents:"), events) }
   0
}

;; Installs the client on an unregistered NSView subclass.
fn _text_client_install(ptr cls) bool {
   if !cls { return false }
   def protocol = _ny_objc_getProtocol(cstr("NSTextInputClient"))
   if !protocol { return false }
   ;; An unimplemented selector resolves to the runtime's forwarding entry.
   def forward = _ny_class_getMethodImplementation(get_class("NSObject"), get_selector("_nytrixTextInputForwardProbe"))
   if !forward { return false }
   mut any forward_stret = forward
   #x86_64 {
      ;; CGRect is returned through a hidden buffer on x86_64 (arm64 has no
      ;; stret entry), so its forwarding IMP is the stret variant.
      def objc = ffi.dlopen("/usr/lib/libobjc.A.dylib", ffi.RTLD_NOW() | ffi.RTLD_GLOBAL())
      forward_stret = objc ? ffi.dlsym(objc, "_objc_msgForward_stret") : 0
   } #endif
   if !forward_stret { return false }
   mut ok = true
   ok = _ny_class_addMethod(cls, get_selector("acceptsFirstResponder"), _text_accepts_first_responder, cstr("c@:")) && ok
   ok = _ny_class_addMethod(cls, get_selector("hasMarkedText"), _text_has_marked, cstr("c@:")) && ok
   ok = _ny_class_addMethod(cls, get_selector("unmarkText"), _text_unmark, cstr("v@:")) && ok
   ok = _ny_class_addMethod(cls, get_selector("insertText:replacementRange:"), _text_insert, cstr("v@:@{_NSRange=QQ}")) && ok
   ok = _ny_class_addMethod(cls, get_selector("validAttributesForMarkedText"), _text_valid_attributes, cstr("@@:")) && ok
   ok = _ny_class_addMethod(cls, get_selector("doCommandBySelector:"), _text_do_command, cstr("v@::")) && ok
   ok = _ny_class_addMethod(cls, get_selector("keyDown:"), _text_key_down, cstr("v@:@")) && ok
   ok = _ny_class_addMethod(cls, get_selector("forwardInvocation:"), _text_forward_invocation, cstr("v@:@")) && ok
   ok = _ny_class_addMethod_imp(cls, get_selector("markedRange"), forward, cstr("{_NSRange=QQ}@:")) && ok
   ok = _ny_class_addMethod_imp(cls, get_selector("selectedRange"), forward, cstr("{_NSRange=QQ}@:")) && ok
   ok = _ny_class_addMethod_imp(cls, get_selector("setMarkedText:selectedRange:replacementRange:"), forward,
      cstr("v@:@{_NSRange=QQ}{_NSRange=QQ}")) && ok
   ok = _ny_class_addMethod_imp(cls, get_selector("attributedSubstringForProposedRange:actualRange:"), forward,
      cstr("@@:{_NSRange=QQ}^{_NSRange=QQ}")) && ok
   ok = _ny_class_addMethod_imp(cls, get_selector("characterIndexForPoint:"), forward, cstr("Q@:{CGPoint=dd}")) && ok
   ok = _ny_class_addMethod_imp(cls, get_selector("firstRectForCharacterRange:actualRange:"), forward_stret,
      cstr("{CGRect={CGPoint=dd}{CGSize=dd}}@:{_NSRange=QQ}^{_NSRange=QQ}")) && ok
   ok && _ny_class_addProtocol(cls, protocol)
}

fn _text_client_enable(any view, int x, int y, int w, int h) bool {
   if !view { return false }
   mut state = _text_state(view)
   if !is_dict(state) { state = _text_new_state() }
   state = _text_save(view, state.set("caret", [x, y, w, h]))
   def window = objc_msgSend(view, get_selector("window"))
   if !window || band(objc_msgSend_i64_sel(window, get_selector("makeFirstResponder:"), view), 0xff) == 0 {
      return false
   }
   _text_save(view, state.set("enabled", true))
   true
}

fn _text_client_disable(any view) bool {
   def state = _text_state(view)
   if !is_dict(state) || !state.get("enabled", false) { return true }
   _text_save(view, state.set("enabled", false))
   ;; discardMarkedText may call back into unmarkText; reread state after it.
   def context = objc_msgSend(view, get_selector("inputContext"))
   if context { objc_msgSend(context, get_selector("discardMarkedText")) }
   _text_clear(view, _text_state(view))
   true
}

fn _text_client_enabled(any view) bool {
   def state = _text_state(view)
   is_dict(state) && bool(state.get("enabled", false))
}

fn _text_client_marked(any view) str {
   def state = _text_state(view)
   is_dict(state) ? to_str(state.get("marked", "")) : ""
}

;; Next queued [kind, text, cursor] event (kind 0 = preedit, 1 = commit), or nil.
fn _text_client_take(any view) any {
   def state = _text_state(view)
   if !is_dict(state) { return nil }
   def events = state.get("events", [])
   if !is_list(events) || events.len == 0 { return nil }
   def first = events.get(0)
   _text_save(view, state.set("events", slice(events, 1, events.len)))
   first
}

fn _text_client_forget(any view) bool {
   if view { _text_clients = _text_clients.delete(_text_key(view)) }
   true
}

fn _cocoa_text_input_window(any self) any {
   if !self { return 0 }
   _find_window_by_handle(objc_msgSend_ptr(self, get_selector("window")))
}

fn _ime_insert_text(any self, any sel, any string_obj, u64 replacement_location=0, u64 replacement_length=0) any {
   "NSTextInputClient insertText:replacementRange: — commits text to this view's window."
   if !string_obj { return 0 }
   _objc_super_insert(self, sel, string_obj, replacement_location, replacement_length)
   def value = _cocoa_text_utf8(string_obj)
   def text, cs = value.get(0, ""), value.get(1, 0)
   def win = _cocoa_text_input_window(self)
   if !win || !cs { return 0 }
   def hwnd = win.get("handle", 0)
   def was_marked = to_str(win.get("ime_marked_text", "")).len > 0
   def mods = int(win.get("ime_key_mods", 0))
   def next_win = win.set("ime_marked_text", "").set("ime_marked_cursor", 0)
   _windows = _windows.set(hwnd, next_win)
   if was_marked { _push_event(next_win, backend_api.EVENT_TEXT_PREEDIT, {"text": "", "cursor": 0}) }
   _push_utf8_char_events(next_win, cs, mods)
   0
}

fn _ime_set_marked_text(any self, any sel, any string_obj, u64 selected_location=0, u64 selected_length=0) any {
   "NSTextInputClient setMarkedText:selectedRange:replacementRange: — publishes per-view composition."
   ;; On x86_64 the trailing replacement NSRange no longer fits the remaining
   ;; argument register and is passed on the stack, so it is not declared
   ;; here. Pass NSTextView "no replacement" ({NSNotFound, 0}), which is what
   ;; AppKit sends for ordinary composition.
   if !string_obj { return 0 }
   _objc_super_marked(self, sel, string_obj, selected_location, selected_length, 0x7fffffffffffffff, 0)
   def value = _cocoa_text_utf8(string_obj)
   def text, cs = value.get(0, ""), value.get(1, 0)
   def win = _cocoa_text_input_window(self)
   if !win { return 0 }
   def cursor = _cocoa_utf16_cursor_to_utf8(cs, text, selected_location)
   def hwnd = win.get("handle", 0)
   def next_win = win.set("ime_marked_text", text).set("ime_marked_cursor", cursor)
   _windows = _windows.set(hwnd, next_win)
   _push_event(next_win, backend_api.EVENT_TEXT_PREEDIT, {"text": text, "cursor": cursor})
   0
}

fn _ime_unmark_text(any self, any sel) any {
   _objc_super_unmark(self, sel)
   def win = _cocoa_text_input_window(self)
   if !win { return 0 }
   def hwnd = win.get("handle", 0)
   if to_str(win.get("ime_marked_text", "")).len > 0 {
      def next_win = win.set("ime_marked_text", "").set("ime_marked_cursor", 0)
      _windows = _windows.set(hwnd, next_win)
      _push_event(next_win, backend_api.EVENT_TEXT_PREEDIT, {"text": "", "cursor": 0})
   }
   0
}

fn _ime_has_marked_text(any self, any sel) bool {
   def win = _cocoa_text_input_window(self)
   win && to_str(win.get("ime_marked_text", "")).len > 0
}

fn _ime_view_accepts_first_responder(any self, any sel) bool { true }

fn _ime_view_key_down(any self, any sel, any event) any {
   if !self || !event { return 0 }
   def win = _cocoa_text_input_window(self)
   if win {
      def hwnd = win.get("handle", 0)
      def flags = objc_msgSend_i64(event, get_selector("modifierFlags"))
      _windows = _windows.set(hwnd, win.set("ime_key_mods", _mods_from_flags(flags)))
   }
   def events = objc_msgSend_ptr(get_class("NSArray"), get_selector("arrayWithObject:"), event)
   if events { objc_msgSend_ptr(self, get_selector("interpretKeyEvents:"), events) }
   if win { _windows = _windows.set(win.get("handle", 0), _windows.get(win.get("handle", 0), win).set("ime_key_mods", 0)) }
   0
}

fn _ime_view_do_command(any self, any sel, any command) any { 0 }
mut _a11y_element_class = 0
mut _a11y_children_by_view = dict(8)
mut _a11y_children_by_element = dict(32)
mut _a11y_node_by_element = dict(64)
mut _a11y_elements_by_window = dict(8)
mut _a11y_arrays_by_window = dict(8)
mut _a11y_pending_actions = dict(8)
mut _a11y_build_failed = false

fn _a11y_view_children(any self, any sel) any {
   _a11y_children_by_view.get(self, 0)
}

fn _a11y_element_children(any self, any sel) any {
   _a11y_children_by_element.get(self, 0)
}

fn _a11y_element_value(any self, any sel) any {
   def node = _a11y_node_by_element.get(self, 0)
   if !is_dict(node) { return 0 }
   def role = to_str(node.get("role", ""))
   if role == "checkbox" || role == "radio" || role == "switch" || role == "menuitem" {
      return objc_msgSend_ptr_i64_arg(get_class("NSNumber"), get_selector("numberWithBool:"), node.get("checked", false) ? 1 : 0)
   }
   if is_nil(node.get("value", nil)) { return 0 }
   if role == "slider" || role == "progressbar" {
      return objc_msgSend_ptr_f64(get_class("NSNumber"), get_selector("numberWithDouble:"), node.get("value", 0.0))
   }
   objc_msgSend_ptr(get_class("NSString"), get_selector("stringWithUTF8String:"), cstr(to_str(node.get("value", ""))))
}

fn _a11y_element_min_value(any self, any sel) any {
   def node = _a11y_node_by_element.get(self, 0)
   if !is_dict(node) || is_nil(node.get("min", nil)) { return 0 }
   objc_msgSend_ptr_f64(get_class("NSNumber"), get_selector("numberWithDouble:"), node.get("min", 0.0))
}

fn _a11y_element_max_value(any self, any sel) any {
   def node = _a11y_node_by_element.get(self, 0)
   if !is_dict(node) || is_nil(node.get("max", nil)) { return 0 }
   objc_msgSend_ptr_f64(get_class("NSNumber"), get_selector("numberWithDouble:"), node.get("max", 0.0))
}

fn _a11y_element_enabled(any self, any sel) bool {
   def node = _a11y_node_by_element.get(self, 0)
   is_dict(node) && !node.get("disabled", false)
}

fn _a11y_element_checked(any self, any sel) bool {
   def node = _a11y_node_by_element.get(self, 0)
   is_dict(node) && !!node.get("checked", false)
}

fn _a11y_element_selected(any self, any sel) bool {
   def node = _a11y_node_by_element.get(self, 0)
   is_dict(node) && !!node.get("selected", false)
}

fn _a11y_element_expanded(any self, any sel) bool {
   def node = _a11y_node_by_element.get(self, 0)
   is_dict(node) && !!node.get("expanded", false)
}

fn _a11y_element_focused(any self, any sel) bool {
   def node = _a11y_node_by_element.get(self, 0)
   is_dict(node) && !!node.get("focused", false)
}

fn _a11y_view_is_element(any self, any sel) bool { true }

fn _a11y_view_role(any self, any sel) any {
   objc_msgSend_ptr(get_class("NSString"), get_selector("stringWithUTF8String:"), cstr("AXGroup"))
}

fn _a11y_role(any role) str {
   def r = to_str(role)
   if r == "button" { return "AXButton" }
   if r == "checkbox" { return "AXCheckBox" }
   if r == "radio" { return "AXRadioButton" }
   if r == "switch" { return "AXCheckBox" }
   if r == "slider" { return "AXSlider" }
   if r == "spinbutton" { return "AXIncrementor" }
   if r == "textbox" || r == "textinput" { return "AXTextField" }
   if r == "combobox" { return "AXPopUpButton" }
   if r == "option" { return "AXStaticText" }
   if r == "tab" { return "AXRadioButton" }
   if r == "treeitem" { return "AXRow" }
   if r == "menuitem" { return "AXMenuItem" }
   if r == "progressbar" { return "AXProgressIndicator" }
   if r == "window" { return "AXWindow" }
   "AXGroup"
}

fn _a11y_subrole(any role) str {
   def r = to_str(role)
   if r == "switch" { return "AXSwitch" }
   if r == "treeitem" { return "AXOutlineRow" }
   ""
}

fn _a11y_role_description(any role) str {
   def r = to_str(role)
   if r == "tab" { return "tab" }
   if r == "switch" { return "switch" }
   if r == "treeitem" { return "outline row" }
   if r == "option" { return "option" }
   ""
}

fn _a11y_frame_in_parent(any bounds, f64 parent_height, any parent_node=0) list {
   if !is_list(bounds) || bounds.len < 4 { return [0.0, 0.0, 0.0, 0.0] }
   def parent_bounds = is_dict(parent_node) ? parent_node.get("bounds", [0, 0, 0, 0]) : [0, 0, 0, 0]
   def parent_x = is_list(parent_bounds) && parent_bounds.len >= 4 ? float(parent_bounds.get(0, 0)) : 0.0
   def parent_y = is_list(parent_bounds) && parent_bounds.len >= 4 ? parent_height - float(parent_bounds.get(1, 0)) - float(parent_bounds.get(3, 0)) : 0.0
   [float(bounds.get(0, 0)) - parent_x,
      parent_height - float(bounds.get(1, 0)) - float(bounds.get(3, 0)) - parent_y,
      float(bounds.get(2, 0)), float(bounds.get(3, 0))]
}

fn _a11y_build_node(any hwnd, any view, any parent, any node, any held) any {
   if !is_dict(node) { _a11y_build_failed = true return 0 }
   def cls = _create_a11y_element_class()
   if !cls { _a11y_build_failed = true return 0 }
   def element = objc_msgSend_ptr(objc_msgSend(cls, get_selector("alloc")), get_selector("initWithAccessibilityContainer:"), parent)
   if !element { _a11y_build_failed = true return 0 }
   mut elements = _a11y_elements_by_window.get(hwnd, [])
   _a11y_elements_by_window = _a11y_elements_by_window.set(hwnd, elements.append(element))
   objc_msgSend_ptr(element, get_selector("setAccessibilityRole:"), objc_msgSend_ptr(get_class("NSString"), get_selector("stringWithUTF8String:"), cstr(_a11y_role(node.get("role", "group")))))
   def subrole = _a11y_subrole(node.get("role", ""))
   if subrole.len > 0 {
      objc_msgSend_ptr(element, get_selector("setAccessibilitySubrole:"),
         objc_msgSend_ptr(get_class("NSString"), get_selector("stringWithUTF8String:"), cstr(subrole)))
   }
   def role_description = _a11y_role_description(node.get("role", ""))
   if role_description.len > 0 {
      objc_msgSend_ptr(element, get_selector("setAccessibilityRoleDescription:"),
         objc_msgSend_ptr(get_class("NSString"), get_selector("stringWithUTF8String:"), cstr(role_description)))
   }
   def label = to_str(node.get("name", ""))
   if label.len > 0 { objc_msgSend_ptr(element, get_selector("setAccessibilityLabel:"), objc_msgSend_ptr(get_class("NSString"), get_selector("stringWithUTF8String:"), cstr(label))) }
   def bounds = node.get("bounds", [0, 0, 0, 0])
   if is_list(bounds) && bounds.len >= 4 {
      def wh = get_size(_windows.get(hwnd, 0))
      def parent_node = _a11y_node_by_element.get(parent, 0)
      def frame = _a11y_frame_in_parent(bounds, float(wh.get(1, 0)), parent_node)
      _objc_msgSend_rect(element, get_selector("setAccessibilityFrameInParentSpace:"),
         frame.get(0), frame.get(1), frame.get(2), frame.get(3))
   }
   _a11y_node_by_element = _a11y_node_by_element.set(element, node.set("_native_window", hwnd))
   mut children = objc_msgSend(objc_msgSend(get_class("NSMutableArray"), get_selector("alloc")), get_selector("init"))
   if !children {
      _a11y_build_failed = true
      objc_msgSend(element, get_selector("release"))
      return 0
   }
   mut arrays = _a11y_arrays_by_window.get(hwnd, [])
   _a11y_arrays_by_window = _a11y_arrays_by_window.set(hwnd, arrays.append(children))
   _a11y_children_by_element = _a11y_children_by_element.set(element, children)
   def kids = node.get("children", [])
   if !is_list(kids) { _a11y_build_failed = true }
   if is_list(kids) {
      for kid in kids {
         def child = _a11y_build_node(hwnd, view, element, kid, held)
         if child {
            objc_msgSend_ptr(children, get_selector("addObject:"), child)
            objc_msgSend(child, get_selector("release"))
         }
      }
   }
   element
}

fn _a11y_rebuild(any hwnd, any tree) bool {
   def win = _windows.get(hwnd, 0)
   if !is_dict(win) { return false }
   def view = win.get("input_view", 0)
   if !view { return false }
   def old = _a11y_arrays_by_window.get(hwnd, [])
   def old_elements = _a11y_elements_by_window.get(hwnd, [])
   def previous_arrays = _a11y_arrays_by_window
   def previous_elements = _a11y_elements_by_window
   def previous_children = _a11y_children_by_element
   def previous_nodes = _a11y_node_by_element
   _a11y_arrays_by_window = _a11y_arrays_by_window.set(hwnd, [])
   _a11y_elements_by_window = _a11y_elements_by_window.set(hwnd, [])
   _a11y_build_failed = false
   mut held = []
   mut roots = objc_msgSend(objc_msgSend(get_class("NSMutableArray"), get_selector("alloc")), get_selector("init"))
   if !roots { _a11y_build_failed = true }
   _a11y_arrays_by_window = _a11y_arrays_by_window.set(hwnd, [roots])
   def windows = tree.get("children", [])
   if !is_list(windows) { _a11y_build_failed = true }
   if is_list(windows) {
      for node in windows {
         def element = _a11y_build_node(hwnd, view, view, node, held)
         if element {
            objc_msgSend_ptr(roots, get_selector("addObject:"), element)
            objc_msgSend(element, get_selector("release"))
         }
      }
   }
   def orphans = tree.get("orphans", [])
   if !is_list(orphans) { _a11y_build_failed = true }
   if is_list(orphans) {
      for node in orphans {
         def element = _a11y_build_node(hwnd, view, view, node, held)
         if element {
            objc_msgSend_ptr(roots, get_selector("addObject:"), element)
            objc_msgSend(element, get_selector("release"))
         }
      }
   }
   if _a11y_build_failed {
      def staged_arrays = _a11y_arrays_by_window.get(hwnd, [])
      def staged_elements = _a11y_elements_by_window.get(hwnd, [])
      if is_list(staged_arrays) { for object in staged_arrays { if object { objc_msgSend(object, get_selector("release")) } } }
      _a11y_arrays_by_window = previous_arrays
      _a11y_elements_by_window = previous_elements
      _a11y_children_by_element = previous_children
      _a11y_node_by_element = previous_nodes
      return false
   }
   _a11y_children_by_view = _a11y_children_by_view.set(view, roots)
   if is_list(old) { for object in old { if object { objc_msgSend(object, get_selector("release")) } } }
   if is_list(old_elements) {
      for element in old_elements {
         _a11y_children_by_element = _a11y_children_by_element.delete(element)
         _a11y_node_by_element = _a11y_node_by_element.delete(element)
      }
   }
   true
}

fn native_accessibility_supported(any win) bool {
   #macos { return available() && !!_create_a11y_element_class() }
   #else { return false }
   #endif
}

fn set_accessibility_tree(any win, any tree) bool {
   #macos {
      if !is_dict(tree) { return false }
      def hwnd = _handle_from(win)
      def record = _windows.get(hwnd, 0)
      if !is_dict(record) { return false }
      if record.get("a11y_tree", 0) == tree { return true }
      if !_a11y_rebuild(hwnd, tree) { return false }
      _windows = _windows.set(hwnd, record.set("a11y_tree", tree))
      NSAccessibilityPostNotification(record.get("input_view", 0), objc_msgSend_ptr(get_class("NSString"), get_selector("stringWithUTF8String:"), cstr("AXLayoutChanged")))
      return true
   }
   #else { return false }
   #endif
}

fn take_accessibility_actions(any win) list {
   #macos {
      def hwnd = _handle_from(win)
      def actions = _a11y_pending_actions.get(hwnd, [])
      _a11y_pending_actions = _a11y_pending_actions.set(hwnd, [])
      return actions
   }
   #else { return [] }
   #endif
}

fn _a11y_queue_action(any self, str action, any value=0) bool {
   def node = _a11y_node_by_element.get(self, 0)
   if !is_dict(node) || node.get("disabled", false) { return false }
   def actions = node.get("actions", [])
   if !is_list(actions) { return false }
   mut found = false
   for allowed in actions { if to_str(allowed) == action { found = true break } }
   if !found { return false }
   def hwnd = node.get("_native_window", 0)
   mut pending = _a11y_pending_actions.get(hwnd, [])
   pending = pending.append({"id": node.get("id", ""), "action": action, "value": value})
   _a11y_pending_actions = _a11y_pending_actions.set(hwnd, pending)
   true
}

fn _a11y_perform_press(any self, any sel) bool { _a11y_queue_action(self, "activate") }

fn _a11y_perform_increment(any self, any sel) bool { _a11y_queue_action(self, "increment") }

fn _a11y_perform_decrement(any self, any sel) bool { _a11y_queue_action(self, "decrement") }

fn _a11y_set_value(any self, any sel, any value) any {
   def decoded = _cocoa_text_utf8(value)
   _a11y_queue_action(self, "set_value", decoded.get(0, ""))
   0
}

fn _create_a11y_element_class() any {
   if _a11y_element_class { return _a11y_element_class }
   def cls = _ny_objc_allocateClassPair(get_class("NSAccessibilityElement"), cstr("NytrixAccessibilityElement"), 0)
   if !cls { return 0 }
   _ny_class_addMethod(cls, get_selector("accessibilityPerformPress"), _a11y_perform_press, cstr("c@:"))
   _ny_class_addMethod(cls, get_selector("accessibilityPerformIncrement"), _a11y_perform_increment, cstr("c@:"))
   _ny_class_addMethod(cls, get_selector("accessibilityPerformDecrement"), _a11y_perform_decrement, cstr("c@:"))
   _ny_class_addMethod(cls, get_selector("setAccessibilityValue:"), _a11y_set_value, cstr("v@:@"))
   _ny_class_addMethod(cls, get_selector("accessibilityChildren"), _a11y_element_children, cstr("@@:"))
   _ny_class_addMethod(cls, get_selector("accessibilityValue"), _a11y_element_value, cstr("@@:"))
   _ny_class_addMethod(cls, get_selector("accessibilityMinValue"), _a11y_element_min_value, cstr("@@:"))
   _ny_class_addMethod(cls, get_selector("accessibilityMaxValue"), _a11y_element_max_value, cstr("@@:"))
   _ny_class_addMethod(cls, get_selector("isAccessibilityEnabled"), _a11y_element_enabled, cstr("c@:"))
   _ny_class_addMethod(cls, get_selector("isAccessibilitySelected"), _a11y_element_selected, cstr("c@:"))
   _ny_class_addMethod(cls, get_selector("isAccessibilityFocused"), _a11y_element_focused, cstr("c@:"))
   _ny_class_addMethod(cls, get_selector("isAccessibilityExpanded"), _a11y_element_expanded, cstr("c@:"))
   _ny_class_addMethod(cls, get_selector("isAccessibilityChecked"), _a11y_element_checked, cstr("c@:"))
   _ny_objc_registerClassPair(cls)
   _a11y_element_class = cls
   cls
}

mut _text_input_view_class = 0

fn _create_text_input_view_class() any {
   if _text_input_view_class { return _text_input_view_class }
   def cls = _ny_objc_allocateClassPair(get_class("NSTextView"), cstr("NytrixTextInputView"), 0)
   if !cls { return 0 }
   _ny_class_addMethod(cls, get_selector("acceptsFirstResponder"), _ime_view_accepts_first_responder, cstr("c@:"))
   _ny_class_addMethod(cls, get_selector("keyDown:"), _ime_view_key_down, cstr("v@:@"))
   _ny_class_addMethod(cls, get_selector("doCommandBySelector:"), _ime_view_do_command, cstr("v@::"))
   _ny_class_addMethod(cls, get_selector("insertText:replacementRange:"), _ime_insert_text, cstr("v@:@{_NSRange=QQ}"))
   _ny_class_addMethod(cls, get_selector("setMarkedText:selectedRange:replacementRange:"), _ime_set_marked_text, cstr("v@:@{_NSRange=QQ}{_NSRange=QQ}"))
   _ny_class_addMethod(cls, get_selector("unmarkText"), _ime_unmark_text, cstr("v@:"))
   _ny_class_addMethod(cls, get_selector("hasMarkedText"), _ime_has_marked_text, cstr("c@:"))
   _ny_class_addMethod(cls, get_selector("touchesBeganWithEvent:"), _cocoa_touches_began, cstr("v@:@"))
   _ny_class_addMethod(cls, get_selector("touchesMovedWithEvent:"), _cocoa_touches_moved, cstr("v@:@"))
   _ny_class_addMethod(cls, get_selector("touchesEndedWithEvent:"), _cocoa_touches_ended, cstr("v@:@"))
   _ny_class_addMethod(cls, get_selector("touchesCancelledWithEvent:"), _cocoa_touches_cancelled, cstr("v@:@"))
   _ny_class_addMethod(cls, get_selector("draggingEntered:"), _drag_enter, cstr("Q@:@"))
   _ny_class_addMethod(cls, get_selector("draggingUpdated:"), _drag_updated, cstr("Q@:@"))
   _ny_class_addMethod(cls, get_selector("performDragOperation:"), _drag_performed, cstr("c@:@"))
   _ny_class_addMethod(cls, get_selector("draggingSession:sourceOperationMaskForDraggingContext:"), _drag_source_operation_mask, cstr("Q@:@Q"))
   _ny_class_addMethod(cls, get_selector("ignoreModifierKeysForDraggingSession:"), _drag_source_ignore_modifiers, cstr("c@:@"))
   _ny_class_addMethod(cls, get_selector("draggingSession:endedAtPoint:operation:"), _drag_source_ended, cstr("v@:@{CGPoint=dd}Q"))
   _ny_class_addMethod(cls, get_selector("accessibilityChildren"), _a11y_view_children, cstr("@@:"))
   _ny_class_addMethod(cls, get_selector("isAccessibilityElement"), _a11y_view_is_element, cstr("c@:"))
   _ny_class_addMethod(cls, get_selector("accessibilityRole"), _a11y_view_role, cstr("@@:"))
   _ny_objc_registerClassPair(cls)
   _text_input_view_class = cls
   cls
}

fn _create_text_input_view() any {
   def cls = _create_text_input_view_class()
   if !cls { return 0 }
   def allocated = objc_msgSend(objc_msgSend(cls, get_selector("alloc")), get_selector("init"))
   if allocated {
      objc_msgSend_i64_arg(allocated, get_selector("setDrawsBackground:"), 0)
      objc_msgSend_i64_arg(allocated, get_selector("setAcceptsTouchEvents:"), 1)
      objc_msgSend_i64_arg(allocated, get_selector("setWantsRestingTouches:"), 1)
      def clear = objc_msgSend(get_class("NSColor"), get_selector("clearColor"))
      if clear { objc_msgSend_ptr(allocated, get_selector("setTextColor:"), clear) }
   }
   allocated
}

fn text_input_disable(any win) bool {
   "Cancels the AppKit marked text and disables composition."
   if !available() { return false }
   def view = get_cocoa_view(win)
   if !view { return false }
   _text_client_disable(view)
}

fn text_input_state(any win) dict {
   "Returns the AppKit text-input state for the specific window."
   if !available() { return dict(4) }
   def view = get_cocoa_view(win)
   if !view { return dict(4) }
   def hwnd = _handle_from(win)
   {"wanted": _text_client_enabled(view), "focused": objc_msgSend_i64(hwnd, get_selector("isKeyWindow")) != 0,
      "shown_preedit": _text_client_marked(view)}
}

fn _drain_text_events(any win) any {
   def view = get_cocoa_view(win)
   if !view { return 0 }
   mut event = _text_client_take(view)
   while is_list(event) && event.len >= 3 {
      def text = to_str(event.get(1, ""))
      if int(event.get(0, 0)) == 0 {
         _push_event(win, EVENT_TEXT_PREEDIT, {"text": text, "cursor": int(event.get(2, -1))})
      } else {
         _push_utf8_char_events(win, cstr(text))
      }
      event = _text_client_take(view)
   }
}

fn _drag_enter(ptr self, ptr sel, ptr sender) u64 {
   "NSDraggingDestination draggingEntered: — accept copy only if offered."
   if !_drag_destination_window(sender) { return 0 }
   band(objc_msgSend_i64(sender, get_selector("draggingSourceOperationMask")), 1)
}

fn _drag_updated(ptr self, ptr sel, ptr sender) u64 {
   "NSDraggingDestination draggingUpdated: — keep accepting offered copy."
   _drag_enter(self, sel, sender)
}

fn _drag_destination_window(any sender) any {
   "Returns the tracked NSWindow receiving this drag, without assuming key-window focus."
   if !sender { return 0 }
   def hwnd = objc_msgSend_ptr(sender, get_selector("draggingDestinationWindow"))
   _find_window_by_handle(hwnd)
}

fn _drag_source_operation_mask(any self, any sel, any session, u64 context) u64 { 1 }

fn _drag_source_ignore_modifiers(any self, any sel, any session) bool { true }

fn _drag_source_ended(any self, any sel, any session, f64 x, f64 y, u64 operation) any {
   def hwnd = objc_msgSend_ptr(self, get_selector("window"))
   def event = _drag_mouse_down_events.get(hwnd, 0)
   if event {
      objc_msgSend(event, get_selector("release"))
      _drag_mouse_down_events = _drag_mouse_down_events.delete(hwnd)
   }
   0
}

fn _cocoa_dropped_file_url(any value) any {
   if !value { return 0 }
   def string_class = get_class("NSString")
   mut url = value
   if objc_msgSend_i64_sel(value, get_selector("isKindOfClass:"), string_class) != 0 {
      url = objc_msgSend_ptr(get_class("NSURL"), get_selector("URLWithString:"), value)
   }
   if !url || objc_msgSend_i64_sel(url,get_selector("isKindOfClass:"),get_class("NSURL"))==0 ||
      objc_msgSend_i64(url, get_selector("isFileURL")) == 0 { return 0 }
   url
}

fn _drag_performed(ptr self, ptr sel, ptr sender) i8 {
   "NSDraggingDestination performDragOperation: — reads pasteboard, pushes EVENT_DROP."
   if !sender { return 0 }
   def win = _drag_destination_window(sender)
   if !win { return 0 }
   def pb = objc_msgSend_ptr(sender, get_selector("draggingPasteboard"))
   if !pb { return 0 }
   def url_classes = objc_msgSend_ptr(get_class("NSArray"), get_selector("arrayWithObject:"), get_class("NSURL"))
   def urls = objc_msgSend_ptr_ptr(pb, get_selector("readObjectsForClasses:options:"), url_classes, 0)
   mut paths = []
   if urls {
      mut i = 0
      def count = objc_msgSend_i64(urls, get_selector("count"))
      while i < count {
         def url = objc_msgSend_ptr_i64_arg(urls, get_selector("objectAtIndex:"), i)
         if url && objc_msgSend_i64(url, get_selector("isFileURL")) {
            def path = objc_msgSend(url, get_selector("path"))
            def cs = objc_msgSend(path, get_selector("UTF8String"))
            if cs { paths = paths.append(str.cstr_to_str(cs)) }
         }
         i += 1
      }
   }
   if paths.len == 0 {
      def url_type = objc_msgSend_ptr(get_class("NSString"), get_selector("stringWithUTF8String:"), cstr("public.file-url"))
      def url_values = objc_msgSend_ptr(pb, get_selector("propertyListForType:"), url_type)
      def array_class = get_class("NSArray")
      if url_values && objc_msgSend_i64_sel(url_values, get_selector("isKindOfClass:"), array_class) != 0 {
         def count = objc_msgSend_i64(url_values, get_selector("count"))
         mut idx = 0
         while idx < count {
            def value = objc_msgSend_ptr_i64_arg(url_values, get_selector("objectAtIndex:"), idx)
            def url = _cocoa_dropped_file_url(value)
            if url {
               def path = objc_msgSend_ptr(url, get_selector("path"))
               def cs = path ? objc_msgSend_ptr(path, get_selector("UTF8String")) : 0
               if cs { paths = paths.append(str.cstr_to_str(cs)) }
            }
            idx += 1
         }
      } else {
         def url_value = url_values ? url_values : objc_msgSend_ptr(pb, get_selector("stringForType:"), url_type)
         if url_value {
            def url = _cocoa_dropped_file_url(url_value)
            if url {
               def path = objc_msgSend_ptr(url, get_selector("path"))
               def cs = path ? objc_msgSend_ptr(path, get_selector("UTF8String")) : 0
               if cs { paths = paths.append(str.cstr_to_str(cs)) }
            }
         }
      }
   }
   if win && paths.len > 0 {
      mut data = dict(8)
      data = data.set("paths", paths)
      _push_event(win, EVENT_DATA_DROP, data)
   }
   paths.len > 0 ? 1 : 0
}

fn _dragging_source_mask(ptr self, ptr sel, ptr session, u64 context) u64 {
   "NSDraggingSource sourceOperationMaskForDraggingContext: — advertise copy."
   1
}

fn _register_file_drop_types(any view) bool {
   if !view { return false }
   def pool = create_autorelease_pool()
   def allocated = objc_msgSend(objc_msgSend(get_class("NSMutableArray"), get_selector("alloc")), get_selector("init"))
   if !allocated {
      drain_autorelease_pool(pool)
      return false
   }
   def names = ["NSFilenamesPboardType", "public.file-url", "NSURLPboardType"]
   mut i = 0
   while i < names.len {
      def name = objc_msgSend_ptr(get_class("NSString"), get_selector("stringWithUTF8String:"), cstr(names.get(i)))
      if name { objc_msgSend_ptr(allocated, get_selector("addObject:"), name) }
      i += 1
   }
   objc_msgSend_ptr(view, get_selector("registerForDraggedTypes:"), allocated)
   objc_msgSend(allocated, get_selector("release"))
   drain_autorelease_pool(pool)
   true
}

mut _delegate_class = 0

fn create_window_delegate() any {
   "Creates and registers a dynamic `NytrixWindowDelegate` class."
   if _delegate_class { return _delegate_class }
   def base = get_class("NSObject")
   def cls = _ny_objc_allocateClassPair(base, cstr("NytrixWindowDelegate"), 0)
   if cls {
      _ny_class_addMethod(cls, get_selector("windowShouldClose:"), _window_delegate_should_close, cstr("c@:@"))
      _ny_class_addMethod(cls, get_selector("windowDidResize:"), _window_delegate_did_resize, cstr("v@:@"))
      _ny_class_addMethod(cls, get_selector("windowDidMiniaturize:"), _window_delegate_did_miniaturize, cstr("v@:@"))
      _ny_class_addMethod(cls, get_selector("windowDidDeminiaturize:"), _window_delegate_did_deminiaturize, cstr("v@:@"))
      _ny_class_addMethod(cls, get_selector("windowDidBecomeKey:"), _window_delegate_did_become_key, cstr("v@:@"))
      _ny_class_addMethod(cls, get_selector("windowDidResignKey:"), _window_delegate_did_resign_key, cstr("v@:@"))
      _ny_class_addMethod(cls, get_selector("windowDidChangeBackingProperties:"), _window_delegate_did_change_backing, cstr("v@:@"))
      _ny_class_addMethod(cls, get_selector("windowDidMove:"), _window_delegate_did_move, cstr("v@:@"))
      _ny_class_addMethod(cls, get_selector("draggingSession:sourceOperationMaskForDraggingContext:"), _dragging_source_mask, cstr("Q@:@Q"))
      _ny_objc_registerClassPair(cls)
      _delegate_class = cls
   }
   cls
}

mut _content_class = 0
mut _content_text_client = false

fn _create_content_view(any hwnd) any {
   if !_content_class {
      def cls = _ny_objc_allocateClassPair(get_class("NSView"), cstr("NytrixContentView"), 0)
      if !cls { return 0 }
      _ny_class_addMethod(cls, get_selector("draggingEntered:"), _drag_enter, cstr("Q@:@"))
      _ny_class_addMethod(cls, get_selector("draggingUpdated:"), _drag_updated, cstr("Q@:@"))
      _ny_class_addMethod(cls, get_selector("performDragOperation:"), _drag_performed, cstr("c@:@"))
      _content_text_client = _text_client_install(cls)
      _ny_objc_registerClassPair(cls)
      _content_class = cls
   }
   def view = objc_msgSend(objc_msgSend(_content_class, get_selector("alloc")), get_selector("init"))
   if !view { return 0 }
   def types = objc_msgSend(get_class("NSMutableArray"), get_selector("array"))
   for type in ["public.file-url", "NSFilenamesPboardType"] {
      def name = objc_msgSend_ptr(get_class("NSString"), get_selector("stringWithUTF8String:"), cstr(type))
      objc_msgSend_ptr(types, get_selector("addObject:"), name)
   }
   objc_msgSend_ptr(view, get_selector("registerForDraggedTypes:"), types)
   objc_msgSend_ptr(hwnd, get_selector("setContentView:"), view)
   objc_msgSend(view, get_selector("release"))
   view
}

fn get_window_content_scale(any win) f64 {
   "Returns the backing scale factor for a Cocoa window."
   if !available() || !win || !is_dict(win) { return 1.0 }
   def hwnd = win.get("handle", 0)
   if !hwnd { return 1.0 }
   float(objc_msgSend_f64(hwnd, get_selector("backingScaleFactor")))
}

fn get_window_monitor(any win) any {
   "Returns the monitor dictionary that the Cocoa window is currently on."
   if !available() || !win || !is_dict(win) { return 0 }
   def hwnd = win.get("handle", 0)
   if !hwnd { return 0 }
   def screen = objc_msgSend_ptr(hwnd, get_selector("screen"))
   if !screen { return 0 }
   def display_id = get_screen_display_id(screen)
   if !display_id { return 0 }
   def monitors = get_monitors()
   mut i = 0
   def monitors_n = monitors.len
   while i < monitors_n {
      def m = monitors.get(i)
      if m.get("handle", 0) == display_id { return m }
      i += 1
   }
   0
}

fn _cocoa_file_urls_from_uri_list(str uri_list) any {
   if uri_list.len>1048576 { return 0 }
   def urls = objc_msgSend(objc_msgSend(get_class("NSMutableArray"), get_selector("alloc")), get_selector("init"))
   def source = objc_msgSend_ptr(get_class("NSString"), get_selector("stringWithUTF8String:"), cstr(uri_list))
   def separator = objc_msgSend_ptr(get_class("NSString"), get_selector("stringWithUTF8String:"), cstr("\n"))
   def lines = objc_msgSend_ptr(source, get_selector("componentsSeparatedByString:"), separator)
   def whitespace = objc_msgSend(get_class("NSCharacterSet"), get_selector("whitespaceAndNewlineCharacterSet"))
   def count = objc_msgSend_i64(lines, get_selector("count"))
   mut i = 0
   while i < count {
      def raw_line = objc_msgSend_ptr_i64_arg(lines, get_selector("objectAtIndex:"), i)
      def line = objc_msgSend_ptr(raw_line, get_selector("stringByTrimmingCharactersInSet:"), whitespace)
      def length = objc_msgSend_i64(line, get_selector("length"))
      def comment_prefix = objc_msgSend_ptr(get_class("NSString"), get_selector("stringWithUTF8String:"), cstr("#"))
      def is_comment = objc_msgSend_i64_arg(line, get_selector("hasPrefix:"), comment_prefix) != 0
      if length > 0 && !is_comment {
         def url = objc_msgSend_ptr(get_class("NSURL"), get_selector("URLWithString:"), line)
         def is_file = url && objc_msgSend_i64(url, get_selector("isFileURL")) != 0
         if !is_file {
            objc_msgSend(urls,get_selector("release"))
            return 0
         }
         objc_msgSend_ptr(urls, get_selector("addObject:"), url)
      }
      i += 1
   }
   urls
}

fn start_file_drag(any win, str uri_list) bool {
   if !available() || !win || !is_dict(win) { return false }
   def hwnd = win.get("handle", 0)
   def view = win.get("input_view", 0)
   def event = _drag_mouse_down_events.get(hwnd, 0)
   if !hwnd || !view || !event || uri_list.len == 0 { return false }
   def pool = create_autorelease_pool()
   def urls = _cocoa_file_urls_from_uri_list(uri_list)
   def url_count = objc_msgSend_i64(urls, get_selector("count"))
   if url_count == 0 {
      objc_msgSend(urls, get_selector("release"))
      drain_autorelease_pool(pool)
      return false
   }
   def items = objc_msgSend(objc_msgSend(get_class("NSMutableArray"), get_selector("alloc")), get_selector("init"))
   mut i = 0
   while i < url_count {
      def url = objc_msgSend_ptr_i64_arg(urls, get_selector("objectAtIndex:"), i)
      def item = objc_msgSend_ptr(objc_msgSend(get_class("NSDraggingItem"), get_selector("alloc")), get_selector("initWithPasteboardWriter:"), url)
      if item {
         def path = objc_msgSend_ptr(url, get_selector("path"))
         def workspace = objc_msgSend(get_class("NSWorkspace"), get_selector("sharedWorkspace"))
         def icon = path && workspace ? objc_msgSend_ptr(workspace, get_selector("iconForFile:"), path) : 0
         _objc_msgSend_rect_object(item, get_selector("setDraggingFrame:contents:"), 0.0, 0.0, 32.0, 32.0, icon)
         objc_msgSend_ptr(items, get_selector("addObject:"), item)
         objc_msgSend(item, get_selector("release"))
      }
      i += 1
   }
   mut any session = 0
   if objc_msgSend_i64(items, get_selector("count")) > 0 {
      session = objc_msgSend_ptr_ptr_ptr(view, get_selector("beginDraggingSessionWithItems:event:source:"), items, event, view)
   }
   objc_msgSend(urls, get_selector("release"))
   objc_msgSend(items, get_selector("release"))
   drain_autorelease_pool(pool)
   !!session
}

fn _cocoa_window_style(bool decorated, bool resizable, bool fullscreen=false, bool transparent=false) int {
   mut style = NSWindowStyleMaskBorderless
   if !fullscreen && decorated {
      style = bor(style, bor(NSWindowStyleMaskTitled,
            bor(NSWindowStyleMaskClosable, NSWindowStyleMaskMiniaturizable)))
   }
   if !fullscreen && resizable { style = bor(style, NSWindowStyleMaskResizable) }
   if transparent { style = bor(style, NSWindowStyleMaskFullSizeContentView) }
   style
}

fn _cocoa_window_style_from_flags(int flags) int {
   _cocoa_window_style(!band(flags, WINDOW_NO_BORDER),
      !band(flags, WINDOW_NO_RESIZE),
      !!band(flags, WINDOW_FULLSCREEN),
      !!band(flags, WINDOW_TRANSPARENT))
}

fn _cocoa_set_frame(any hwnd, any x, any y, any w, any h) bool {
   if !available() || !hwnd { return false }
   #macos {
      def rect = malloc(32)
      if !rect { return false }
      store_layout(rect, "CocoaRect", float(x), float(y), float(w), float(h))
      _objc_msgSend_rect_display(hwnd, get_selector("setFrame:display:"), rect, 1)
      free(rect)
      return true
   }
   false
}

fn _cocoa_apply_style(any hwnd, int style) bool {
   if !available() || !hwnd { return false }
   objc_msgSend_i64_arg(hwnd, get_selector("setStyleMask:"), style)
   def view = objc_msgSend(hwnd, get_selector("contentView"))
   if view { objc_msgSend_ptr(hwnd, get_selector("makeFirstResponder:"), view) }
   true
}

fn _icon_image_width(any image) int {
   if !is_dict(image) { return 0 }
   int(image.get("width", image.get("w", 0)))
}

fn _icon_image_height(any image) int {
   if !is_dict(image) { return 0 }
   int(image.get("height", image.get("h", 0)))
}

fn _icon_image_pixels(any image) any {
   if !is_dict(image) { return 0 }
   image.get("pixels_ptr",
      image.get("pixels",
         image.get("data", 0)))
}

fn _icon_pixel_source_len(any pixels) int {
   if is_str(pixels) || is_bytes(pixels) || is_list(pixels) || is_tuple(pixels) { return pixels.len }
   if is_ptr(pixels) { return -1 }
   0
}

fn _icon_pixel_byte(any pixels, int index) int {
   if is_ptr(pixels) || is_str(pixels) || is_bytes(pixels) { return load8(pixels, index) }
   if is_list(pixels) || is_tuple(pixels) { return pixels.get(index, 0) }
   0
}

fn _abs_int(int x) int { x < 0 ? 0 - x : x }

fn _choose_icon_image(any images, int wanted_w=128, int wanted_h=128) any {
   if is_dict(images) { return images }
   if !is_list(images) && !is_tuple(images) { return false }
   mut best = false
   mut best_score = 1 << 30
   mut i = 0
   def images_n = images.len
   while i < images_n {
      def image = images.get(i, 0)
      def iw = _icon_image_width(image)
      def ih = _icon_image_height(image)
      if iw > 0 && ih > 0 {
         def score = _abs_int(iw - wanted_w) * 1000 + _abs_int(ih - wanted_h)
         if !best || score < best_score {
            best = image
            best_score = score
         }
      }
      i += 1
   }
   best
}

fn _copy_rgba_pixels(any dst, any pixels, int bytes) bool {
   if !dst || !pixels || bytes <= 0 { return false }
   if is_ptr(pixels) || is_str(pixels) || is_bytes(pixels) {
      memcpy(dst, pixels, bytes)
      return true
   }
   if !is_list(pixels) && !is_tuple(pixels) { return false }
   mut i = 0
   while i < bytes {
      store8(dst, _icon_pixel_byte(pixels, i), i)
      i += 1
   }
   true
}

fn _cocoa_nsimage_from_rgba(any image) any {
   if !available() || !is_dict(image) { return 0 }
   def width = _icon_image_width(image)
   def height = _icon_image_height(image)
   def pixels = _icon_image_pixels(image)
   def bytes = width * height * 4
   def have = _icon_pixel_source_len(pixels)
   if width <= 0 || height <= 0 || !pixels || (have >= 0 && have < bytes) { return 0 }
   def rep_cls = get_class("NSBitmapImageRep")
   def img_cls = get_class("NSImage")
   if !rep_cls || !img_cls { return 0 }
   def color_space = objc_msgSend_ptr(get_class("NSString"),
      get_selector("stringWithUTF8String:"), cstr("NSCalibratedRGBColorSpace"))
   def rep = objc_msgSend_bitmap_init(objc_msgSend(rep_cls, get_selector("alloc")),
      get_selector("initWithBitmapDataPlanes:pixelsWide:pixelsHigh:bitsPerSample:samplesPerPixel:hasAlpha:isPlanar:colorSpaceName:bitmapFormat:bytesPerRow:bitsPerPixel:"),
      0, width, height, 8, 4, 1, 0, color_space,
      NSBitmapFormatAlphaNonpremultiplied, width * 4, 32)
   if !rep { return 0 }
   def data = objc_msgSend(rep, get_selector("bitmapData"))
   if !data || !_copy_rgba_pixels(data, pixels, bytes) {
      objc_msgSend(rep, get_selector("release"))
      return 0
   }
   def native = objc_msgSend_size(objc_msgSend(img_cls, get_selector("alloc")),
      get_selector("initWithSize:"), width, height)
   if !native {
      objc_msgSend(rep, get_selector("release"))
      return 0
   }
   objc_msgSend_ptr(native, get_selector("addRepresentation:"), rep)
   objc_msgSend(rep, get_selector("release"))
   native
}

fn set_window_monitor(any win, any monitor, int xpos, int ypos, int width, int height, int refresh_rate=0) any {
   "Moves a Cocoa window into borderless monitor mode or restores windowed placement."
   if !available() || !win || !is_dict(win) { return win }
   def hwnd = win.get("handle", 0)
   if !hwnd { return win }
   def pool = create_autorelease_pool()
   if monitor {
      def display_id = _handle_from(monitor)
      def screen = get_screen_for_display_id(display_id)
      def frame = get_screen_frame(screen)
      def mode = get_video_mode(monitor)
      def fallback_w = frame ? frame.get("width", win.get("w", 1)) : win.get("w", 1)
      def fallback_h = frame ? frame.get("height", win.get("h", 1)) : win.get("h", 1)
      def target_w = width > 0 ? width : (mode ? mode.get("width", fallback_w) : fallback_w)
      def target_h = height > 0 ? height : (mode ? mode.get("height", fallback_h) : fallback_h)
      if !win.get("monitor", 0) {
         def pos = get_pos(win)
         def size = get_size(win)
         win = win.set("windowed_x", pos.get(0, win.get("x", xpos)))
         win = win.set("windowed_y", pos.get(1, win.get("y", ypos)))
         win = win.set("windowed_w", size.get(0, win.get("w", width)))
         win = win.set("windowed_h", size.get(1, win.get("h", height)))
         win = win.set("windowed_style", int(objc_msgSend_i64(hwnd, get_selector("styleMask"))))
         win = win.set("windowed_level", int(objc_msgSend_i64(hwnd, get_selector("level"))))
      }
      if display_id && target_w > 0 && target_h > 0 && !win.get("previous_mode", 0) {
         def previous = _set_display_mode(display_id, target_w, target_h, refresh_rate)
         if previous { win = win.set("previous_mode", previous) }
      }
      _cocoa_apply_style(hwnd, NSWindowStyleMaskBorderless)
      objc_msgSend_i64_arg(hwnd, get_selector("setLevel:"), NSMainMenuWindowLevel + 1)
      objc_msgSend_i64_arg(hwnd, get_selector("setHasShadow:"), 0)
      def fx = frame ? frame.get("x", xpos) : xpos
      def fy = frame ? frame.get("y", ypos) : ypos
      def fw = frame ? frame.get("width", target_w) : target_w
      def fh = frame ? frame.get("height", target_h) : target_h
      _cocoa_set_frame(hwnd, fx, fy, fw, fh)
      objc_msgSend_ptr(hwnd, get_selector("makeKeyAndOrderFront:"), 0)
      win = win.set("monitor", monitor)
      win = win.set("monitor_display_id", display_id)
      win = win.set("fullscreen", true)
      win = win.set("x", fx).set("y", fy).set("w", fw).set("h", fh)
      win = win.set("flags", bor(int(win.get("flags", 0)), WINDOW_FULLSCREEN))
   } else {
      win = _restore_display_mode(win)
      def decorated = !band(int(win.get("flags", 0)), WINDOW_NO_BORDER)
      def resizable = !band(int(win.get("flags", 0)), WINDOW_NO_RESIZE)
      def transparent = !!band(int(win.get("flags", 0)), WINDOW_TRANSPARENT)
      def style = win.get("windowed_style", _cocoa_window_style(decorated, resizable, false, transparent))
      _cocoa_apply_style(hwnd, style)
      objc_msgSend_i64_arg(hwnd, get_selector("setHasShadow:"), 1)
      objc_msgSend_i64_arg(hwnd, get_selector("setLevel:"), win.get("windowed_level", band(int(win.get("flags", 0)), WINDOW_FLOATING) ? NSFloatingWindowLevel : NSNormalWindowLevel))
      def rx = xpos >= 0 ? xpos : win.get("windowed_x", win.get("x", 0))
      def ry = ypos >= 0 ? ypos : win.get("windowed_y", win.get("y", 0))
      def rw = width > 0 ? width : win.get("windowed_w", win.get("w", 1))
      def rh = height > 0 ? height : win.get("windowed_h", win.get("h", 1))
      _cocoa_set_frame(hwnd, rx, ry, rw, rh)
      win = win.set("monitor", 0)
      win = win.set("monitor_display_id", 0)
      win = win.set("fullscreen", false)
      win = win.set("x", rx).set("y", ry).set("w", rw).set("h", rh)
      win = win.set("flags", band(int(win.get("flags", 0)), bnot(WINDOW_FULLSCREEN)))
   }
   _windows = _windows.set(hwnd, win)
   drain_autorelease_pool(pool)
   win
}

fn get_key_name(any win, int key, int scancode) str {
   "Returns the keyboard-layout key name via the _COCOA_KEY_MAP reverse lookup."
   if key >= 32 && key <= 126 { return str.chr(key) }
   mut i = 0
   def key_map_n = _COCOA_KEY_MAP.len
   while i < key_map_n {
      def entry = _COCOA_KEY_MAP.get(i)
      if entry && entry.get(1) == key {
         def sc = entry.get(0)
         if sc >= 0 && key >= 32 && key < 127 { return str.chr(key) }
      }
      i += 1
   }
   ""
}

fn set_window_icon(any win, any images) bool {
   "Applies a best-effort AppKit application icon from Ny RGBA image dictionaries."
   if !available() { return false }
   def pool = create_autorelease_pool()
   def app = shared_application()
   if !app {
      drain_autorelease_pool(pool)
      return false
   }
   mut ok = true
   if !images || ((is_list(images) || is_tuple(images)) && images.len == 0) {
      objc_msgSend_ptr(app, get_selector("setApplicationIconImage:"), 0)
   } else {
      def image = _choose_icon_image(images, 128, 128)
      def native = _cocoa_nsimage_from_rgba(image)
      if native {
         objc_msgSend_ptr(app, get_selector("setApplicationIconImage:"), native)
         objc_msgSend(native, get_selector("release"))
      } else {
         ok = false
      }
   }
   if ok && is_dict(win) {
      def hwnd = win.get("handle", 0)
      if hwnd { _windows = _windows.set(hwnd, win.set("icon_images", images)) }
   }
   drain_autorelease_pool(pool)
   ok
}

fn get_key_state(any win, int key) int {
   "Returns the Cocoa key state from the local dictionary."
   if !win || !is_dict(win) { return 0 }
   win.get(f"key_{key}", 0)
}

fn get_mouse_button_state(any win, int btn) int {
   "Returns the Cocoa mouse button state from the local dictionary."
   if !win || !is_dict(win) { return 0 }
   win.get(f"mouse_button_{btn}", 0)
}

fn touch_count(any win) int {
   if !is_dict(win) { return 0 }
   def points = win.get("touch_points", [])
   is_list(points) ? points.len : 0
}

fn touch_pos(any win, int index) list {
   def points = is_dict(win) ? win.get("touch_points", []) : []
   if !is_list(points) || index < 0 || index >= points.len { return [0.0, 0.0] }
   def point = points.get(index)
   [float(point.get("x", 0.0)), float(point.get("y", 0.0))]
}

fn touch_active(any win, int index) bool { touch_count(win) > index && index >= 0 }

fn touch_id(any win, int index) int {
   def points = is_dict(win) ? win.get("touch_points", []) : []
   if !is_list(points) || index < 0 || index >= points.len { return -1 }
   int(points.get(index).get("id", -1))
}

fn get_cursor_pos(any win) list {
   "Returns the current cursor position relative to the Cocoa window."
   if !available() || !win || !is_dict(win) { return [0.0, 0.0] }
   [float(win.get("mouse_x", 0)), float(win.get("mouse_y", 0))]
}

fn set_cursor_pos(any win, any x, any y) bool {
   "Warps the cursor to(x, y) in window-local coordinates using CGWarpMouseCursorPosition."
   if !available() || !win || !is_dict(win) { return false }
   def win_x, win_y = float(win.get("x", 0)), float(win.get("y", 0))
   def win_h = float(win.get("h", 600))
   def screen_y = win_y + win_h - float(y)
   CGWarpMouseCursorPosition(win_x + float(x), screen_y) == 0
}

fn create_cursor(any image, int xhot=0, int yhot=0) any {
   "Creates an AppKit NSCursor from a Ny RGBA8 image dictionary."
   if !available() { return 0 }
   def pool = create_autorelease_pool()
   def native = _cocoa_nsimage_from_rgba(image)
   if !native {
      drain_autorelease_pool(pool)
      return 0
   }
   def cls = get_class("NSCursor")
   mut handle = 0
   if cls {
      handle = objc_msgSend_ptr_point(objc_msgSend(cls, get_selector("alloc")),
         get_selector("initWithImage:hotSpot:"), native, xhot, yhot)
   }
   objc_msgSend(native, get_selector("release"))
   drain_autorelease_pool(pool)
   if !handle { return 0 }
   mut c = dict(8)
   c = c.set("handle", handle)
   c = c.set("shared", false)
   c = c.set("image", image)
   c = c.set("xhot", xhot)
   c = c.set("yhot", yhot)
   c
}

fn create_standard_cursor(int shape) any {
   "Creates an AppKit-backed standard cursor object."
   if !available() { return 0 }
   def cls = get_class("NSCursor")
   if !cls { return 0 }
   mut private_sel = ""
   match shape {
      RESIZE_EW_CURSOR -> { private_sel = "_windowResizeEastWestCursor" }
      RESIZE_NS_CURSOR -> { private_sel = "_windowResizeNorthSouthCursor" }
      RESIZE_NWSE_CURSOR -> { private_sel = "_windowResizeNorthWestSouthEastCursor" }
      RESIZE_NESW_CURSOR -> { private_sel = "_windowResizeNorthEastSouthWestCursor" }
      _ -> { private_sel = "" }
   }
   mut handle = 0
   if private_sel != "" {
      def priv = get_selector(private_sel)
      if priv && objc_msgSend_i64_sel(cls, get_selector("respondsToSelector:"), priv) != 0 {
         handle = objc_msgSend_sel(cls, get_selector("performSelector:"), priv)
      }
   }
   mut sel = ""
   if !handle {
      match shape {
         ARROW_CURSOR -> { sel = "arrowCursor" }
         IBEAM_CURSOR -> { sel = "IBeamCursor" }
         CROSSHAIR_CURSOR -> { sel = "crosshairCursor" }
         POINTING_HAND_CURSOR -> { sel = "pointingHandCursor" }
         RESIZE_EW_CURSOR -> { sel = "resizeLeftRightCursor" }
         RESIZE_NS_CURSOR -> { sel = "resizeUpDownCursor" }
         RESIZE_NWSE_CURSOR -> { sel = "resizeLeftRightCursor" }
         RESIZE_NESW_CURSOR -> { sel = "resizeUpDownCursor" }
         RESIZE_ALL_CURSOR -> { sel = "openHandCursor" }
         NOT_ALLOWED_CURSOR -> { sel = "operationNotAllowedCursor" }
         _ -> { sel = "arrowCursor" }
      }
      handle = objc_msgSend_ptr(cls, get_selector(sel), 0)
   }
   if !handle { return 0 }
   mut c = dict(8)
   c = c.set("handle", handle)
   c = c.set("shared", true)
   c = c.set("shape", shape)
   c
}

fn destroy_cursor(any cursor) bool {
   "Destroys a Cocoa cursor object when it owns native resources."
   if !cursor || !is_dict(cursor) { return true }
   if !cursor.get("shared", false) {
      def handle = cursor.get("handle", 0)
      if handle { objc_msgSend(handle, get_selector("release")) }
   }
   true
}

fn set_cursor(any win, any cursor) bool {
   "Applies an AppKit cursor."
   if !available() { return false }
   def handle = _handle_from(cursor)
   if handle {
      objc_msgSend_ptr(handle, get_selector("set"), 0)
      true
   } else { false }
}

fn show_window(any win) bool {
   "Show a native Cocoa window."
   if !available() || !win || !is_dict(win) { return false }
   def hwnd = win.get("handle", 0)
   if !hwnd { return false }
   def pool = create_autorelease_pool()
   def next_win = _windows.get(hwnd, win).set("visible", true)
   _windows = _windows.set(hwnd, next_win)
   objc_msgSend_ptr(hwnd, get_selector("makeKeyAndOrderFront:"), 0)
   drain_autorelease_pool(pool)
   true
}

fn hide_window(any win) bool {
   "Hide a native Cocoa window."
   if !available() || !win || !is_dict(win) { return false }
   def hwnd = win.get("handle", 0)
   if !hwnd { return false }
   def pool = create_autorelease_pool()
   objc_msgSend_ptr(hwnd, get_selector("orderOut:"), 0)
   _windows = _windows.set(hwnd, win.set("visible", false))
   drain_autorelease_pool(pool)
   true
}

fn iconify_window(any win) bool {
   "Iconify a native Cocoa window."
   if !available() || !win || !is_dict(win) { return false }
   def hwnd = win.get("handle", 0)
   if !hwnd { return false }
   def pool = create_autorelease_pool()
   objc_msgSend_ptr(hwnd, get_selector("miniaturize:"), 0)
   drain_autorelease_pool(pool)
   true
}

fn maximize_window(any win) bool {
   "Maximize a native Cocoa window."
   if !available() || !win || !is_dict(win) { return false }
   def hwnd = win.get("handle", 0)
   if !hwnd { return false }
   def pool = create_autorelease_pool()
   if objc_msgSend_i64(hwnd, get_selector("isZoomed")) == 0 { objc_msgSend_ptr(hwnd, get_selector("zoom:"), 0) }
   drain_autorelease_pool(pool)
   true
}

fn restore_window(any win) bool {
   "Restore a native Cocoa window."
   if !available() || !win || !is_dict(win) { return false }
   def hwnd = win.get("handle", 0)
   if !hwnd { return false }
   def pool = create_autorelease_pool()
   if objc_msgSend_i64(hwnd, get_selector("isMiniaturized")) != 0 { objc_msgSend_ptr(hwnd, get_selector("deminiaturize:"), 0) } elif objc_msgSend_i64(hwnd, get_selector("isZoomed")) != 0 { objc_msgSend_ptr(hwnd, get_selector("zoom:"), 0) }
   drain_autorelease_pool(pool)
   true
}

fn set_title(any win, str title) bool {
   "Updates the Cocoa native window title."
   if !available() || !win || !is_dict(win) || !title { return false }
   def hwnd = win.get("handle", 0)
   if !hwnd { return false }
   def pool = create_autorelease_pool()
   objc_msgSend_ptr(hwnd, get_selector("setTitle:"),
      objc_msgSend_ptr(get_class("NSString"), get_selector("stringWithUTF8String:"), cstr(to_str(title))))
   drain_autorelease_pool(pool)
   true
}

fn set_window_title(any win, str title) bool { set_title(win, title) }

fn get_window_attrib(any win, int attrib) int {
   "Returns the value of the specified window attribute."
   if !available() || !win || !is_dict(win) { return 0 }
   def hwnd = win.get("handle", 0)
   if !hwnd { return 0 }
   match attrib {
      FOCUSED -> { return objc_msgSend_i64(hwnd, get_selector("isKeyWindow")) != 0 ? 1 : 0 }
      ICONIFIED -> { return objc_msgSend_i64(hwnd, get_selector("isMiniaturized")) != 0 ? 1 : 0 }
      MAXIMIZED -> { return objc_msgSend_i64(hwnd, get_selector("isZoomed")) != 0 ? 1 : 0 }
      VISIBLE -> { return objc_msgSend_i64(hwnd, get_selector("isVisible")) != 0 ? 1 : 0 }
      RESIZABLE -> {
         def style = objc_msgSend_u64(hwnd, get_selector("styleMask"))
         return band(style, NSWindowStyleMaskResizable) != 0 ? 1 : 0
      }
      DECORATED -> {
         def style = objc_msgSend_u64(hwnd, get_selector("styleMask"))
         return band(style, NSWindowStyleMaskTitled) != 0 ? 1 : 0
      }
      FLOATING -> {
         return objc_msgSend_i64(hwnd, get_selector("level")) > 0 ? 1 : 0
      }
      _ -> { return 0 }
   }
}

fn set_window_opacity(any win, f64 opacity) bool {
   "Sets the whole-window alpha value for a Cocoa window."
   if !available() || !win || !is_dict(win) { return false }
   def hwnd = win.get("handle", 0)
   if !hwnd { return false }
   objc_msgSend_arg_f64(hwnd, get_selector("setAlphaValue:"), float(opacity))
   true
}

fn set_window_resizable(any win, bool enabled) bool {
   "Toggles the Cocoa window's resizable style mask bit."
   if !available() || !win || !is_dict(win) { return false }
   def hwnd = win.get("handle", 0)
   if !hwnd { return false }
   mut style = int(objc_msgSend_i64(hwnd, get_selector("styleMask")))
   if enabled { style = bor(style, NSWindowStyleMaskResizable) }
   else { style = band(style, bnot(NSWindowStyleMaskResizable)) }
   objc_msgSend_i64_arg(hwnd, get_selector("setStyleMask:"), style)
   _windows = _windows.set(hwnd, win.set("resizable", enabled))
   true
}

fn set_window_decorated(any win, bool enabled) bool {
   "Toggles window decorations for a Cocoa window."
   if !available() || !win || !is_dict(win) { return false }
   def hwnd = win.get("handle", 0)
   if !hwnd { return false }
   mut style = int(objc_msgSend_i64(hwnd, get_selector("styleMask")))
   if enabled {
      style = bor(style, bor(NSWindowStyleMaskTitled, NSWindowStyleMaskClosable))
      style = band(style, bnot(NSWindowStyleMaskBorderless))
   } else {
      style = bor(style, NSWindowStyleMaskBorderless)
      style = band(style, bnot(bor(NSWindowStyleMaskTitled, NSWindowStyleMaskClosable)))
   }
   objc_msgSend_i64_arg(hwnd, get_selector("setStyleMask:"), style)
   def view = objc_msgSend(hwnd, get_selector("contentView"))
   if view { objc_msgSend_ptr(hwnd, get_selector("makeFirstResponder:"), view) }
   _windows = _windows.set(hwnd, win.set("decorated", enabled))
   true
}

fn set_window_floating(any win, bool enabled) bool {
   "Toggles the always-on-top state of a Cocoa window."
   if !available() || !win || !is_dict(win) { return false }
   def hwnd = win.get("handle", 0)
   if !hwnd { return false }
   def level = enabled ? NSFloatingWindowLevel : NSNormalWindowLevel
   objc_msgSend_i64_arg(hwnd, get_selector("setLevel:"), level)
   _windows = _windows.set(hwnd, win.set("floating", enabled))
   true
}

fn _get_nswindow_rect(any win, str key_name) list {
   if !available() || !win { return [0, 0, 0, 0] }
   def hwnd = _handle_from(win)
   if !hwnd { return [0, 0, 0, 0] }
   def pool = create_autorelease_pool()
   def key = objc_msgSend_ptr(get_class("NSString"), get_selector("stringWithUTF8String:"), cstr(key_name))
   def boxed = objc_msgSend_ptr(hwnd, get_selector("valueForKey:"), key)
   if !boxed {
      drain_autorelease_pool(pool)
      return [0, 0, 0, 0]
   }
   def desc = objc_msgSend(boxed, get_selector("description"))
   def utf8 = objc_msgSend(desc, get_selector("UTF8String"))
   def res = _rect_dict_from_string(to_str(utf8))
   drain_autorelease_pool(pool)
   if !res { return [0, 0, 0, 0] }
   [res.get("x", 0), res.get("y", 0), res.get("width", 0), res.get("height", 0)]
}

fn get_pos(any win) list {
   "Returns the bottom-left Cocoa screen coordinates [x, y] of a window's client area."
   if !is_dict(win) { return [0, 0] }
   if !available() || !win.get("handle", 0) { return [win.get("x", 0), win.get("y", 0)] }
   def frame = _get_nswindow_rect(win, "frame")
   def content = _get_nswindow_rect(win, "contentLayoutRect")
   if frame.get(2, 0) <= 0 { return [win.get("x", 0), win.get("y", 0)] }
   [frame.get(0) + content.get(0), frame.get(1) + content.get(1)]
}

fn set_pos(any win, int x, int y) bool {
   "Moves a Cocoa window so its client area starts at screen coordinates [x, y]."
   if !available() || !win || !is_dict(win) { return false }
   def hwnd = win.get("handle", 0)
   if !hwnd { return false }
   def current = _get_nswindow_rect(win, "frame")
   def content = _get_nswindow_rect(win, "contentLayoutRect")
   def w = current.get(2)
   def h = current.get(3)
   def frame_x = float(x) - float(content.get(0, 0))
   def frame_y = float(y) - float(content.get(1, 0))
   objc_msgSend_rect_u64_i64_i8(hwnd, get_selector("setFrame:display:"), frame_x, frame_y, float(w), float(h), 1, 1, 0)
   true
}

fn get_size(any win) list {
   "Returns the pixel size [width, height] of a Cocoa window's client area."
   def rect = _get_nswindow_rect(win, "contentLayoutRect")
   def w = rect.get(2)
   def h = rect.get(3)
   if (w <= 0 || h <= 0) && is_dict(win) { return [win.get("w", 0), win.get("h", 0)] }
   [w, h]
}

fn set_size(any win, int w, int h) bool {
   "Resizes a Cocoa window so its client area has width `w` and height `h`."
   if !available() || !win || !is_dict(win) { return false }
   def hwnd = win.get("handle", 0)
   if !hwnd { return false }
   def current = _get_nswindow_rect(win, "frame")
   def content = _get_nswindow_rect(win, "contentLayoutRect")
   def frame_w = float(w) + current.get(2) - content.get(2)
   def frame_h = float(h) + current.get(3) - content.get(3)
   objc_msgSend_rect_u64_i64_i8(hwnd, get_selector("setFrame:display:"),
      current.get(0), current.get(1), frame_w, frame_h, 1, 1, 0)
   true
}

fn get_framebuffer_size(any win) list {
   "Returns the backing pixel size of the Cocoa window's content view."
   def size = get_size(win)
   def scale = get_window_content_scale(win)
   [int(float(size.get(0)) * scale), int(float(size.get(1)) * scale)]
}

fn create_basic_window(str title, int width, int height, int x=0, int y=0, int flags=0) any {
   "Create a native `NSWindow` through AppKit."
   if !available() { return 0 }
   def pool = create_autorelease_pool()
   def cls = get_class("NSWindow")
   if !cls {
      drain_autorelease_pool(pool)
      return 0
   }
   def win_obj = objc_msgSend(cls, get_selector("alloc"))
   if !win_obj {
      drain_autorelease_pool(pool)
      return 0
   }
   def style = _cocoa_window_style_from_flags(flags)
   def hwnd = objc_msgSend_rect_u64_i64_i8(win_obj, get_selector("initWithContentRect:styleMask:backing:defer:"),
      float(x), float(y), float(width), float(height), style, 2, 0)
   mut delegate = 0
   mut any input_view = 0
   if hwnd {
      objc_msgSend_ptr(hwnd, get_selector("setTitle:"),
         objc_msgSend_ptr(get_class("NSString"), get_selector("stringWithUTF8String:"), cstr(to_str(title))))
      input_view = _create_text_input_view()
      if input_view {
         objc_msgSend_ptr(hwnd, get_selector("setContentView:"), input_view)
         _register_file_drop_types(input_view)
         objc_msgSend_ptr(hwnd, get_selector("makeFirstResponder:"), input_view)
      }
      def delegate_cls = create_window_delegate()
      delegate = objc_msgSend(objc_msgSend(delegate_cls, get_selector("alloc")), get_selector("init"))
      objc_msgSend_ptr(hwnd, get_selector("setDelegate:"), delegate)
      _create_content_view(hwnd)
      objc_msgSend_ptr_i64(hwnd, get_selector("setAcceptsMouseMovedEvents:"), 1)
      if band(flags, WINDOW_TRANSPARENT) { objc_msgSend_i64_arg(hwnd, get_selector("setOpaque:"), 0) }
      if band(flags, WINDOW_FLOATING) { objc_msgSend_i64_arg(hwnd, get_selector("setLevel:"), NSFloatingWindowLevel) }
   }
   def win = {
      "handle": hwnd,
      "input_view": input_view,
      "title": to_str(title),
      "x": x,
      "y": y,
      "w": width,
      "h": height,
      "flags": flags,
      "decorated": !band(flags, WINDOW_NO_BORDER),
      "resizable": !band(flags, WINDOW_NO_RESIZE),
      "floating": !!band(flags, WINDOW_FLOATING),
      "fullscreen": !!band(flags, WINDOW_FULLSCREEN),
      "maximized": !!band(flags, WINDOW_MAXIMIZE),
      "visible": !band(flags, WINDOW_HIDE),
      "delegate": delegate
   }
   if hwnd {
      _windows = _windows.set(hwnd, win)
      if !band(flags, WINDOW_HIDE) { objc_msgSend_ptr(hwnd, get_selector("makeKeyAndOrderFront:"), 0) }
      if band(flags, WINDOW_MINIMIZE) { objc_msgSend_ptr(hwnd, get_selector("miniaturize:"), 0) }
      if band(flags, WINDOW_MAXIMIZE) { objc_msgSend_ptr(hwnd, get_selector("zoom:"), 0) }
   }
   drain_autorelease_pool(pool)
   _windows.get(hwnd, win)
}

fn destroy_basic_window(any win) bool {
   "Closes and releases a native `NSWindow`."
   if !available() || !win || !is_dict(win) { return false }
   def hwnd = win.get("handle", 0)
   if !hwnd { return false }
   win = _restore_display_mode(win)
   _release_drag_event(hwnd)
   def view = get_cocoa_view(win)
   if view {
      _text_client_disable(view)
      _text_client_forget(view)
   }
   def drag_event = _drag_mouse_down_events.get(hwnd, 0)
   if drag_event {
      objc_msgSend(drag_event, get_selector("release"))
      _drag_mouse_down_events = _drag_mouse_down_events.delete(hwnd)
   }
   def a11y = _a11y_arrays_by_window.get(hwnd, [])
   if is_list(a11y) { for object in a11y { if object { objc_msgSend(object, get_selector("release")) } } }
   def elements = _a11y_elements_by_window.get(hwnd, [])
   if is_list(elements) {
      for element in elements {
         _a11y_children_by_element = _a11y_children_by_element.delete(element)
         _a11y_node_by_element = _a11y_node_by_element.delete(element)
      }
   }
   def input_view = win.get("input_view", 0)
   if input_view { _a11y_children_by_view = _a11y_children_by_view.delete(input_view) }
   _a11y_arrays_by_window = _a11y_arrays_by_window.delete(hwnd)
   _a11y_elements_by_window = _a11y_elements_by_window.delete(hwnd)
   _a11y_pending_actions = _a11y_pending_actions.delete(hwnd)
   _windows = _windows.set(hwnd, 0)
   objc_msgSend_ptr(hwnd, get_selector("setDelegate:"), 0)
   objc_msgSend_ptr(hwnd, get_selector("orderOut:"), 0)
   objc_msgSend(hwnd, get_selector("close"))
   def delegate = win.get("delegate", 0)
   if delegate { objc_msgSend(delegate, get_selector("release")) }
   true
}

fn _check_monitor_changes() any {
   "Diffs current display IDs against known list; emits CONNECTED/DISCONNECTED to all windows."
   def ids = get_active_display_ids()
   if !_displays_initialized {
      _known_display_ids = ids
      _displays_initialized = true
      return 0
   }
   mut cur_set = dict(8)
   mut i = 0
   def ids_n = ids.len
   while i < ids_n {
      cur_set = cur_set.set(ids.get(i), 1)
      i += 1
   }
   mut old_set = dict(8)
   i = 0
   def known_display_ids_n = _known_display_ids.len
   while i < known_display_ids_n {
      old_set = old_set.set(_known_display_ids.get(i), 1)
      i += 1
   }
   i = 0
   while i < ids_n {
      def did = ids.get(i)
      if !old_set.contains(did) {
         mut data = dict(8)
         data = data.set("display_id", did)
         def keys = dict_keys(_windows)
         mut j = 0
         def keys_n = keys.len
         while j < keys_n {
            def w = _windows.get(keys.get(j), 0)
            if is_dict(w) { _push_event(w, EVENT_MONITOR_CONNECTED, data) }
            j += 1
         }
      }
      i += 1
   }
   i = 0
   while i < known_display_ids_n {
      def did = _known_display_ids.get(i)
      if !cur_set.contains(did) {
         mut data = dict(8)
         data = data.set("display_id", did)
         def keys = dict_keys(_windows)
         mut j = 0
         def keys_n = keys.len
         while j < keys_n {
            def w = _windows.get(keys.get(j), 0)
            if is_dict(w) { _push_event(w, EVENT_MONITOR_DISCONNECTED, data) }
            j += 1
         }
      }
      i += 1
   }
   _known_display_ids = ids
}

fn poll_window_events(any win, int max_events=64) list {
   "Drains Cocoa AppKit events for the given window and returns translated Nytrix events."
   if !available() { return [win, []] }
   _check_monitor_changes()
   def app = shared_application()
   if !app { return [win, []] }
   def mode_str = objc_msgSend_ptr(get_class("NSString"), get_selector("stringWithUTF8String:"), cstr("kCFRunLoopDefaultMode"))
   def past_date = objc_msgSend(get_class("NSDate"), get_selector("distantPast"))
   mut drained = 0
   while drained < max_events {
      def ev = objc_msgSend_ptr_u64_ptr_ptr_i64(app, get_selector("nextEventMatchingMask:untilDate:inMode:dequeue:"),
         NSEventMaskAny, past_date, mode_str, 1)
      if !ev { break }
      def translated = _translate_event(ev)
      if translated && is_list(translated) {
         def ev_win = translated.get(1, 0)
         if ev_win { _push_event(ev_win, translated.get(0, 0), translated.get(3, 0)) }
      }
      ;; AppKit still owns native controls, window chrome, the responder chain
      ;; and drag sessions. Translating an event does not dispatch it.
      send_event(ev)
      drained += 1
   }
   _drain_text_events(win)
   def handle = win.get("handle", 0)
   mut out = []
   mut remaining = []
   mut i = 0
   def pending_events_n = _pending_events.len
   while i < pending_events_n {
      def ev = _pending_events.get(i)
      def ev_handle = ev.get(2, 0)
      def ev_win = ev.get(1, 0)
      def matched = ev_handle == handle || (is_dict(ev_win) && ev_win.get("handle", 0) == handle)
      if matched && out.len < max_events { out = out.append(ev) } else { remaining = remaining.append(ev) }
      i += 1
   }
   _pending_events = remaining
   def next_win = _windows.get(handle, win)
   [next_win, out]
}

fn vulkan_supported() bool {
   "Returns true if the Cocoa backend supports Vulkan(requires MoltenVK)."
   true
}

fn vulkan_required_extensions() list {
   "Returns the Vulkan instance extensions required for a macOS surface."
   if !_cocoa_vk_ext_ptrs {
      _cocoa_vk_ext_surface = cstr("VK_KHR_surface")
      _cocoa_vk_ext_metal = cstr("VK_EXT_metal_surface")
      def arr = malloc(16)
      if !arr { return [0, 0] }
      store64_h(arr, _cocoa_vk_ext_surface, 0)
      store64_h(arr, _cocoa_vk_ext_metal, 8)
      _cocoa_vk_ext_ptrs = [2, arr]
   }
   _cocoa_vk_ext_ptrs
}

mut any _cocoa_vk_ext_ptrs = nil
mut _cocoa_vk_ext_surface = 0
mut _cocoa_vk_ext_metal = 0

fn get_cocoa_window(any win) any {
   "Returns the native NSWindow pointer for the given window dict."
   if is_dict(win) { win.get("handle", 0) } else { win }
}

fn get_cocoa_monitor(any mon) any {
   "Returns the CGDirectDisplayID for the given monitor dict."
   if is_dict(mon) { mon.get("handle", 0) } else { 0 }
}

fn get_cocoa_view(any win) any {
   "Returns the NSView(content view) for the given window."
   def hwnd = _handle_from(win)
   if !hwnd { return 0 }
   objc_msgSend_ptr(hwnd, get_selector("contentView"))
}

#main {
   assert(get_backend_name() == "cocoa", "cocoa backend name")
   mut touch_probe = {"handle": 0xc0ca, "touch_points": []}
   touch_probe = _cocoa_touch_apply(touch_probe, 1, "trackpad-a", 0.2, 0.4)
   def touch_probe_id = touch_id(touch_probe, 0)
   assert(touch_probe_id > 0 && touch_count(touch_probe) == 1 &&
      touch_active(touch_probe, 0) && touch_pos(touch_probe, 0) == [0.2, 0.4],
      "Cocoa touch begin retains a stable ID and normalized contact position")
   touch_probe = _cocoa_touch_apply(touch_probe, 2, "trackpad-a", 0.3, 0.5)
   assert(touch_id(touch_probe, 0) == touch_probe_id && touch_pos(touch_probe, 0) == [0.3, 0.5],
      "Cocoa touch move updates position without changing ID")
   touch_probe = _cocoa_touch_apply(touch_probe, 8, "trackpad-a", 0.3, 0.5)
   assert(touch_count(touch_probe) == 0 && _pending_events.get(_pending_events.len - 1).get(0) == EVENT_TOUCH_END,
      "Cocoa touch end removes its active contact")
   touch_probe = _cocoa_touch_apply(touch_probe, 1, "trackpad-b", 0.6, 0.7)
   touch_probe = _cocoa_touch_apply(touch_probe, 16, "trackpad-b", 0.6, 0.7)
   def cancelled_touch_event = _pending_events.get(_pending_events.len - 1)
   assert(touch_count(touch_probe) == 0 && cancelled_touch_event.get(0) == EVENT_TOUCH_CANCEL,
      "Cocoa touch cancellation clears contact state and emits cancel")
   assert(_a11y_role("spinbutton") == "AXIncrementor" && _a11y_role("option") == "AXStaticText" &&
      _a11y_role("tab") == "AXRadioButton" && _a11y_role("treeitem") == "AXRow",
      "Cocoa roles cover all GUI-emitted interactive item types")
   assert(_a11y_subrole("switch") == "AXSwitch" && _a11y_subrole("treeitem") == "AXOutlineRow",
      "Cocoa exposes switch and outline-row subroles")
   assert(_a11y_role_description("tab") == "tab" && _a11y_role_description("switch") == "switch" &&
      _a11y_role_description("treeitem") == "outline row",
      "Cocoa accessibility role descriptions preserve semantic widget names")
   assert(_a11y_frame_in_parent([20, 16, 10, 8], 100.0,
         {"bounds": [5, 7, 40, 30]} ) == [15.0, 13.0, 10.0, 8.0],
      "Cocoa nested accessibility bounds subtract the parent origin in both axes")
   def str ime_cursor_probe = "A😀B"
   def ime_cursor_bytes = cstr(ime_cursor_probe)
   assert(_cocoa_utf16_cursor_to_utf8(ime_cursor_bytes, ime_cursor_probe, 0) == 0 &&
      _cocoa_utf16_cursor_to_utf8(ime_cursor_bytes, ime_cursor_probe, 1) == 1 &&
      _cocoa_utf16_cursor_to_utf8(ime_cursor_bytes, ime_cursor_probe, 3) == 5 &&
      _cocoa_utf16_cursor_to_utf8(ime_cursor_bytes, ime_cursor_probe, 4) == 6,
      "Cocoa IME UTF-16 selection offsets convert to UTF-8 preedit byte offsets")
   if !available() {
      assert(get_class("NSApplication") == 0 && get_selector("sharedApplication") == 0, "cocoa objc fallback")
      assert(shared_application() == 0 && create_autorelease_pool() == 0 && !drain_autorelease_pool(0), "cocoa app fallback")
      assert(!set_activation_policy_regular() && !finish_launching() && !activate_ignoring_other_apps(), "cocoa launch fallback")
      assert(!install_app_delegate() && get_monitors() == [] && get_primary_monitor() == 0, "cocoa delegate fallback")
      assert(get_monitor_name(0) == "Unknown Monitor" && get_monitor_pos(0) == [0, 0], "cocoa monitor fallback")
      assert(get_monitor_workarea(0) == [0, 0, 0, 0] && get_monitor_physical_size(0) == [0, 0], "cocoa monitor geometry fallback")
      assert(get_monitor_content_scale(0) == [1.0, 1.0] && !get_video_mode(0) && get_video_modes(0) == [], "cocoa video fallback")
      assert(!get_gamma_ramp({"handle": 0}) && !set_gamma_ramp({"handle": 0}, {"size": 0}), "cocoa gamma fallback")
      assert(!set_clipboard(0, "probe") && get_clipboard(0) == "", "cocoa clipboard fallback")
      assert(next_event() == 0 && wait_events(0) == 0 && current_event() == 0, "cocoa event fallback")
      assert(!send_event(0) && !update_windows() && !run_app() && !stop_app(), "cocoa run fallback")
      assert(request_user_attention() == 0 && !post_event(0), "cocoa attention fallback")
      def win = {"handle": 0, "key_" + to_str(backend_api.KEY_A): 1, "mouse_button_0": 1, "mouse_x": 2, "mouse_y": 3, "x": 4, "y": 5, "w": 10, "h": 20}
      assert(get_key_name(win, backend_api.KEY_A, 0) == "A" && get_key_state(win, backend_api.KEY_A) == 1, "cocoa key fallback")
      assert(get_mouse_button_state(win, 0) == 1 && get_cursor_pos(win) == [0.0, 0.0] && !set_cursor_pos(win, 1, 2), "cocoa cursor fallback")
      assert(create_cursor(0, 1, 2) == 0 && create_standard_cursor(backend_api.ARROW_CURSOR) == 0 && destroy_cursor(0), "cocoa cursor create fallback")
      assert(!set_cursor(win, 0) && !show_window(win) && !hide_window(win), "cocoa visibility fallback")
      assert(!iconify_window(win) && !maximize_window(win) && !restore_window(win) && !set_title(win, "probe"), "cocoa window action fallback")
      assert(get_window_attrib(win, backend_api.FOCUSED) == 0 && !set_window_opacity(win, 0.5), "cocoa attrib fallback")
      assert(!set_window_resizable(win, true) && !set_window_decorated(win, true) && !set_window_floating(win, true), "cocoa style fallback")
      assert(get_pos(win) == [4, 5] && !set_pos(win, 1, 2) && get_size(win) == [10, 20] && !set_size(win, 3, 4), "cocoa geometry fallback")
      assert(get_framebuffer_size(win) == [10, 20] && create_basic_window("probe", 32, 24) == 0 && !destroy_basic_window(win), "cocoa framebuffer fallback")
      assert(poll_window_events(win) == [win, []] && vulkan_supported(), "cocoa poll fallback")
      assert(vulkan_required_extensions().get(0, 0) == 2 && create_surface(0, win, 0, 0) == -1, "cocoa vulkan fallback")
      assert(get_window_content_scale(win) == 1.0 && get_window_monitor(win) == 0, "cocoa window monitor fallback")
      assert(set_window_monitor(win, {"handle": 123}, 0, 0, 10, 10) == win, "cocoa set monitor fallback")
      assert(get_cocoa_window(win) == 0 && get_cocoa_monitor({"handle": 123}) == 123 && get_cocoa_view(win) == 0, "cocoa raw handles")
   } else {
      def hidden = create_basic_window("cocoa hidden drop registration", 32, 24, 0, 0, WINDOW_HIDE)
      assert(hidden && !hidden.get("visible", true), "hidden Cocoa window creation")
      def pos = get_pos(hidden)
      assert(set_pos(hidden, int(pos.get(0)) + 17, int(pos.get(1)) + 23),
         "Cocoa hidden-window position setter")
      def moved = get_pos(hidden)
      assert(moved.get(0) == int(pos.get(0)) + 17 && moved.get(1) == int(pos.get(1)) + 23,
         "Cocoa client-origin position round trip")
      assert(set_size(hidden, 48, 36) && get_size(hidden) == [48, 36],
         "Cocoa set_size preserves requested content dimensions")
      def view = hidden.get("input_view", 0)
      def types = view ? objc_msgSend_ptr(view, get_selector("registeredDraggedTypes")) : 0
      assert(types && objc_msgSend_i64(types, get_selector("count")) >= 3,
         "hidden Cocoa window registers legacy and modern file drop types")
      def tree = {"children": [{"id": "kept", "role": "checkbox", "name": "Kept", "checked": true, "value": nil}]}
      assert(set_accessibility_tree(hidden, tree), "Cocoa accessibility initial tree")
      def before_children = objc_msgSend_ptr(view, get_selector("accessibilityChildren"))
      assert(before_children && objc_msgSend_i64(before_children, get_selector("count")) == 1,
         "Cocoa accessibility initial children")
      def checkbox_element = objc_msgSend_ptr_i64_arg(before_children, get_selector("objectAtIndex:"), 0)
      def checkbox_value = checkbox_element ? _a11y_element_value(checkbox_element, 0) : 0
      assert(checkbox_value && objc_msgSend_i64(checkbox_value, get_selector("boolValue")) != 0,
         "Cocoa checkbox value remains available when generic value is nil")
      assert(!set_accessibility_tree(hidden,
            {"children": [{"id": "bad", "children": "invalid"}]}),
         "Cocoa accessibility rejects malformed nested children")
      def after_children = objc_msgSend_ptr(view, get_selector("accessibilityChildren"))
      assert(after_children == before_children && objc_msgSend_i64(after_children, get_selector("count")) == 1,
         "Cocoa accessibility preserves old hierarchy after failed rebuild")
      assert(destroy_basic_window(hidden), "hidden Cocoa window cleanup")
   }
   print("✓ core.os.render.window.platform.cocoa self-test passed")
}
