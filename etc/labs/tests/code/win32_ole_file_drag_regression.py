#!/usr/bin/env python3
"""Exercise Win32 URI-list to CF_HDROP conversion with MinGW and Wine."""
from pathlib import Path
import os
import shutil
import subprocess
import sys
import tempfile


def main():
    cc = shutil.which("x86_64-w64-mingw32-gcc")
    wine = shutil.which("wine")
    if not cc or not wine:
        print("Win32 OLE file drag regression skipped (MinGW and Wine are required)")
        return 0

    root = Path(__file__).resolve().parents[4]
    with tempfile.TemporaryDirectory(prefix="ny-win32-ole-drag-") as temp:
        source = Path(temp) / "drag.c"
        exe = Path(temp) / "drag.exe"
        source.write_text(r'''#include "core/os/ui/window/platform/win32/ole_file_drag.h"
int main(void) {
  HGLOBAL h = ny_make_hdrop("#comment\r\nfile:///C:/Program%20Files/a.txt\r\nfile://server/share/b.txt\n");
  wchar_t path[260];
  if (!h) return 1;
  if (DragQueryFileW((HDROP)h, 0xffffffffu, NULL, 0) != 2) return 2;
  if (DragQueryFileW((HDROP)h, 0, path, 260) == 0 || wcscmp(path, L"C:\\Program Files\\a.txt")) return 3;
  if (DragQueryFileW((HDROP)h, 1, path, 260) == 0 || wcscmp(path, L"\\\\server\\share\\b.txt")) return 4;
  GlobalFree(h);
  if (ny_make_hdrop("https://example.com/file.txt")) return 5;
  if (ny_make_hdrop("file:///C:/bad%2.txt")) return 6;
  if (ny_make_hdrop("file://server")) return 7;
  return 0;
}
''')
        subprocess.run([cc, "-std=c11", "-Wall", "-Wextra", "-Werror",
                        "-I", str(root), str(source), "-lole32", "-luuid",
                        "-lshell32", "-o", str(exe)], check=True, timeout=20)
        subprocess.run([wine, str(exe)], check=True, timeout=10,
                       env={**os.environ, "WINEDEBUG": "-all"})
    print("Win32 OLE file drag URI conversion passed")
    return 0


if __name__ == "__main__":
    sys.exit(main())
