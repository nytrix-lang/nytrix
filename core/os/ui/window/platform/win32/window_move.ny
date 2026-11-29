;; Win32 native helper for initiating custom titlebar movement.
module core.os.ui.window.platform.win32.window_move(start_native_window_move)

#windows {
   #include "core/os/ui/window/platform/win32/window_move.h"
   extern "" {
      fn nytrix_win32_start_window_move(ptr hwnd) i32
   }
}

fn start_native_window_move(any hwnd) bool {
   if !hwnd { return false }
   #windows { return nytrix_win32_start_window_move(hwnd) != 0 }
   #else { return false }
   #endif
}
