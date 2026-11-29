#ifndef NYTRIX_WIN32_WINDOW_MOVE_H
#define NYTRIX_WIN32_WINDOW_MOVE_H

#include <windows.h>

static inline BOOL nytrix_win32_start_window_move(HWND hwnd) {
  POINT point;
  if (!hwnd || !GetCursorPos(&point)) return FALSE;
  ReleaseCapture();
  SendMessageW(hwnd, WM_NCLBUTTONDOWN, HTCAPTION,
               MAKELPARAM((WORD)point.x, (WORD)point.y));
  return TRUE;
}

#endif
