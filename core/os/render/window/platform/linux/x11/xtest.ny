;; Keywords: x11 xtest input inject capture screenshot automation headless test
;; Synthetic input and window capture for driving an app under X11 or Xwayland.
;; Opens its own display connection, finds a top-level window by title, sends
;; XTest key/button/motion events and reads the window back as an RGB image.
;; Used by core.os.render.viewer.base.diagnostics.drive for headless game and UI runs.
;; References:
;; - core.os.render.window.platform.linux.x11
;; - core.math.parse.img.png
module core.os.render.window.platform.linux.x11.xtest(open, close, find_window, window_title, focus, origin, size, key, key_tap, button, move_to, move_by, capture, save_png)
use core
use core.str as cstr
use core.os.time (msleep)
use core.os (file_write)
use core.math.parse.img.png as png

#linux {
   #link "libX11.so.6"
   #link "libXtst.so.6"
   extern "X11" {
      fn _x_open(ptr name) ptr as "XOpenDisplay"
      fn _x_close(ptr d) i32 as "XCloseDisplay"
      fn _x_flush(ptr d) i32 as "XFlush"
      fn _x_sync(ptr d, i32 discard) i32 as "XSync"
      fn _x_free(ptr p) i32 as "XFree"
      fn _x_root(ptr d) u64 as "XDefaultRootWindow"
      fn _x_query_tree(ptr d, u64 w, ptr root, ptr parent, ptr children, ptr count) i32 as "XQueryTree"
      fn _x_fetch_name(ptr d, u64 w, ptr name) i32 as "XFetchName"
      fn _x_set_focus(ptr d, u64 w, i32 revert, u64 t) i32 as "XSetInputFocus"
      fn _x_raise(ptr d, u64 w) i32 as "XRaiseWindow"
      fn _x_translate(ptr d, u64 src, u64 dst, i32 x, i32 y, ptr dx, ptr dy, ptr child) i32 as "XTranslateCoordinates"
      fn _x_attrs(ptr d, u64 w, ptr attrs) i32 as "XGetWindowAttributes"
      fn _x_keysym(ptr name) u64 as "XStringToKeysym"
      fn _x_keycode(ptr d, u64 sym) i32 as "XKeysymToKeycode"
      fn _x_get_image(ptr d, u64 w, i32 x, i32 y, u32 width, u32 height, u64 planes, i32 format) ptr as "XGetImage"
   }
   extern "Xtst" {
      fn _t_key(ptr d, u32 code, i32 press, u64 delay) i32 as "XTestFakeKeyEvent"
      fn _t_button(ptr d, u32 b, i32 press, u64 delay) i32 as "XTestFakeButtonEvent"
      fn _t_motion(ptr d, i32 screen, i32 x, i32 y, u64 delay) i32 as "XTestFakeMotionEvent"
      fn _t_rel(ptr d, i32 dx, i32 dy, u64 delay) i32 as "XTestFakeRelativeMotionEvent"
   }
} #else {
   fn _x_open(..._a) ptr { 0 }
   fn _x_close(..._a) i32 { 0 }
   fn _x_flush(..._a) i32 { 0 }
   fn _x_sync(..._a) i32 { 0 }
   fn _x_free(..._a) i32 { 0 }
   fn _x_root(..._a) u64 { 0 }
   fn _x_query_tree(..._a) i32 { 0 }
   fn _x_fetch_name(..._a) i32 { 0 }
   fn _x_set_focus(..._a) i32 { 0 }
   fn _x_raise(..._a) i32 { 0 }
   fn _x_translate(..._a) i32 { 0 }
   fn _x_attrs(..._a) i32 { 0 }
   fn _x_keysym(..._a) u64 { 0 }
   fn _x_keycode(..._a) i32 { 0 }
   fn _x_get_image(..._a) ptr { 0 }
   fn _t_key(..._a) i32 { 0 }
   fn _t_button(..._a) i32 { 0 }
   fn _t_motion(..._a) i32 { 0 }
   fn _t_rel(..._a) i32 { 0 }
} #endif

fn open(str name="") ptr {
   "Opens an X display (DISPLAY when `name` is empty). Returns 0 on failure."
   if name.len > 0 { return _x_open(cstr(name)) }
   _x_open(0)
}

fn close(ptr d) int {
   "Closes a display opened with open()."
   if !d { return 0 }
   _x_close(d)
   1
}

fn window_title(ptr d, int w) str {
   "Returns the WM_NAME of window `w`, or an empty string."
   def ptr slot = zalloc(8)
   mut str out = ""
   if _x_fetch_name(d, w, slot) != 0 {
      def ptr name = load64_h(slot, 0)
      if name { out = cstr_to_str(name) _x_free(name) }
   }
   free(slot)
   out
}

fn _children(ptr d, int w) list {
   def ptr root = zalloc(8)
   def ptr parent = zalloc(8)
   def ptr kids = zalloc(8)
   def ptr count = zalloc(8)
   mut list out = []
   if _x_query_tree(d, w, root, parent, kids, count) != 0 {
      def ptr arr = load64_h(kids, 0)
      def int n = load32(count, 0)
      for i in range(n) { out = append(out, load64_h(arr, i * 8)) }
      if arr { _x_free(arr) }
   }
   free(root, parent, kids, count)
   out
}

fn _viewable(ptr d, int w) bool {
   ;; XWindowAttributes.map_state, 2 = IsViewable. Focusing any other window is
   ;; a BadMatch error, which ends the process.
   def ptr attrs = zalloc(256)
   def bool seen = _x_attrs(d, w, attrs) != 0 && load32(attrs, 92) == 2
   free(attrs)
   seen
}

fn find_window(ptr d, str prefix) int {
   "Searches the window tree breadth-first for a visible window whose title starts with `prefix`. Returns 0 when none matches."
   if !d { return 0 }
   ;; Breadth-first over an append-only queue.
   mut list todo = [_x_root(d)]
   mut int at = 0
   while at < todo.len {
      def int w = todo[at]
      at += 1
      if cstr.startswith(window_title(d, w), prefix) && _viewable(d, w) { return w }
      for c in _children(d, w) { todo = append(todo, c) }
   }
   0
}

fn focus(ptr d, int w) int {
   "Raises window `w` and gives it keyboard focus."
   _x_raise(d, w)
   _x_set_focus(d, w, 1, 0)
   _x_flush(d)
   1
}

fn origin(ptr d, int w) list {
   "Returns the window's top-left corner in root coordinates as [x, y]."
   def ptr px = zalloc(8)
   def ptr py = zalloc(8)
   def ptr child = zalloc(8)
   _x_translate(d, w, _x_root(d), 0, 0, px, py, child)
   def int x = load32(px, 0)
   def int y = load32(py, 0)
   free(px, py, child)
   [x >= 2147483648 ? x - 4294967296 : x, y >= 2147483648 ? y - 4294967296 : y]
}

fn size(ptr d, int w) list {
   "Returns [width, height] of window `w`."
   def ptr a = zalloc(256)
   _x_attrs(d, w, a)
   def int width = load32(a, 8)
   def int height = load32(a, 12)
   free(a)
   [width, height]
}

fn key(ptr d, str name, bool down) bool {
   "Presses or releases the key with X keysym name `name` (\"w\", \"space\", \"Control_L\", \"F5\")."
   def int sym = _x_keysym(cstr(name))
   if sym == 0 { return false }
   def int code = _x_keycode(d, sym) & 255
   if code == 0 { return false }
   _t_key(d, code, down ? 1 : 0, 0)
   _x_flush(d)
   true
}

fn key_tap(ptr d, str name, int hold_ms=70) bool {
   "Presses and releases a key."
   if !key(d, name, true) { return false }
   msleep(hold_ms)
   key(d, name, false)
}

fn button(ptr d, int b, bool down) int {
   "Presses or releases mouse button `b` (1 left, 2 middle, 3 right)."
   _t_button(d, b, down ? 1 : 0, 0)
   _x_flush(d)
   1
}

fn move_to(ptr d, int x, int y) int {
   "Moves the pointer to root coordinates (x, y)."
   _t_motion(d, -1, x, y, 0)
   _x_flush(d)
   1
}

fn move_by(ptr d, int dx, int dy) int {
   "Moves the pointer by a relative amount (raw mouse look)."
   _t_rel(d, dx, dy, 0)
   _x_flush(d)
   1
}

fn capture(ptr d, int w) any {
   "Reads window `w` into {width, height, channels: 3, data} (RGB bytes). Returns 0 when the read fails."
   def list wh = size(d, w)
   def int width = wh[0]
   def int height = wh[1]
   if width < 1 || height < 1 { return 0 }
   _x_sync(d, 0)
   ;; ZPixmap = 2, all planes.
   def ptr img = _x_get_image(d, w, 0, 0, width, height, 0xffffffff, 2)
   if !img { return 0 }
   def ptr src = load64_h(img, 16)
   def int stride = load32(img, 44)
   def int bpp = load32(img, 48)
   if bpp != 32 && bpp != 24 {
      _x_free(src) _x_free(img)
      return 0
   }
   def int step = bpp / 8
   def bytes out = bytes(width * height * 3)
   def ptr dst = out
   for y in range(height) {
      def int row = y * stride
      def int o = y * width * 3
      for x in range(width) {
         def int s = row + x * step
         ;; Little-endian BGRX.
         store8(dst, load8(src, s + 2), o + x * 3)
         store8(dst, load8(src, s + 1), o + x * 3 + 1)
         store8(dst, load8(src, s), o + x * 3 + 2)
      }
   }
   _x_free(src)
   _x_free(img)
   {"width": width, "height": height, "channels": 3, "data": out}
}

fn save_png(any img, str path) bool {
   "Writes an image from capture() as PNG."
   if !is_dict(img) { return false }
   def data = png.encode({"width": img["width"], "height": img["height"], "channels": 3, "data": img["data"], "filter": 1})
   if !data { return false }
   match file_write(path, data) { ok(n) -> { _ = n return true } err(e) -> { _ = e return false } }
}
