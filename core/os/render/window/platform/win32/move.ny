;; Keywords: move win32 platform window ui os
;; Win32 native helper for initiating custom titlebar movement.
;; References:
;; - core.os.render.window.platform.win32
module core.os.render.window.platform.win32.move(start_native_window_move)
use core

#windows {
   #link "user32"
   extern "" {
      fn GetCursorPos(ptr point) i32
      fn ReleaseCapture() i32
      fn SendMessageW(ptr hwnd, u32 message, u64 wparam, i64 lparam) i64
   }
}

fn start_native_window_move(any hwnd) bool {
   if !hwnd { return false }
   #windows {
      def point = zalloc(8)
      if !point { return false }
      if GetCursorPos(point) == 0 {
         free(point)
         return false
      }
      def packed32 = (load32(point, 0) & 0xffff) | ((load32(point, 4) & 0xffff) << 16)
      def packed = packed32 >= 0x80000000 ? packed32 - 0x100000000 : packed32
      free(point)
      ReleaseCapture()
      SendMessageW(hwnd, 0x00a1, 2, packed)
      return true
   }
   #else { return false }
   #endif
}
