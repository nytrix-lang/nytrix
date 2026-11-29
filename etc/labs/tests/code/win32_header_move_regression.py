#!/usr/bin/env python3
"""Verify Win32 custom-titlebar movement forwards the current screen point."""
from pathlib import Path
import os
import shutil
import subprocess
import sys
import tempfile


SOURCE = r'''#include <windows.h>
#include "core/os/ui/window/platform/win32/window_move.h"
static LPARAM received_point;
static WPARAM received_hit_test;
static UINT received_message;
static LRESULT CALLBACK window_proc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp) {
  if (msg == WM_NCLBUTTONDOWN) {
    received_message = msg; received_hit_test = wp; received_point = lp; return 0;
  }
  return DefWindowProcW(hwnd, msg, wp, lp);
}
int main(void) {
  WNDCLASSW wc = {0}; wc.lpfnWndProc = window_proc;
  wc.hInstance = GetModuleHandleW(NULL); wc.lpszClassName = L"NytrixHeaderMoveRegression";
  if (!RegisterClassW(&wc)) return 1;
  HWND hwnd = CreateWindowW(wc.lpszClassName, L"Header move", WS_OVERLAPPED,
                            10, 10, 100, 80, NULL, NULL, wc.hInstance, NULL);
  if (!hwnd) return 2;
  POINT expected = {140, 120};
  if (!SetCursorPos(expected.x, expected.y)) return 3;
  if (!nytrix_win32_start_window_move(hwnd)) return 4;
  DestroyWindow(hwnd);
  if (received_message != WM_NCLBUTTONDOWN || received_hit_test != HTCAPTION ||
      (short)LOWORD(received_point) != expected.x ||
      (short)HIWORD(received_point) != expected.y) return 5;
  return 0;
}
'''


def main():
    cc, wine, xvfb = (shutil.which(x) for x in
                      ("x86_64-w64-mingw32-gcc", "wine", "xvfb-run"))
    if not cc or not wine or not xvfb:
        print("Win32 header-move regression skipped (MinGW, Wine, and Xvfb are required)")
        return 0
    root = Path(__file__).resolve().parents[4]
    with tempfile.TemporaryDirectory(prefix="ny-win32-header-move-") as temp:
        source, exe = Path(temp) / "move.c", Path(temp) / "move.exe"
        source.write_text(SOURCE)
        subprocess.run([cc, "-std=c11", "-Wall", "-Wextra", "-Werror",
                        "-I", str(root), str(source), "-o", str(exe)],
                       check=True, timeout=20)
        subprocess.run([xvfb, "-a", wine, str(exe)], check=True, timeout=20,
                       env={**os.environ, "WINEDEBUG": "-all"})
    print("Win32 header move message and screen point passed under Wine")
    return 0


if __name__ == "__main__":
    sys.exit(main())
