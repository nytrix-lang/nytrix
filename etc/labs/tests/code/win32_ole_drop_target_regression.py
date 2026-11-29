#!/usr/bin/env python3
"""Exercise an accepted Win32 OLE file drop between two native windows."""
from pathlib import Path
import os
import shutil
import subprocess
import sys
import tempfile


SOURCE = r'''#include <windows.h>
#include <ole2.h>
#include <stdio.h>
#include "core/os/ui/window/platform/win32/ole_file_drag.h"
typedef struct Target { IDropTarget iface; LONG refs, enters, drops, payload_ok; } Target;
static HRESULT STDMETHODCALLTYPE query(IUnknown *p, REFIID iid, void **out) {
  if (!out) return E_POINTER;
  *out = NULL;
  if (IsEqualIID(iid, &IID_IUnknown) || IsEqualIID(iid, &IID_IDropTarget)) {
    *out = p; InterlockedIncrement(&((Target *)p)->refs); return S_OK;
  }
  return E_NOINTERFACE;
}
static ULONG STDMETHODCALLTYPE addref(IUnknown *p) { return (ULONG)InterlockedIncrement(&((Target *)p)->refs); }
static ULONG STDMETHODCALLTYPE release(IUnknown *p) { return (ULONG)InterlockedDecrement(&((Target *)p)->refs); }
static HRESULT STDMETHODCALLTYPE enter(IDropTarget *p, IDataObject *d, DWORD keys, POINTL pt, DWORD *effect) {
  (void)keys; (void)pt;
  Target *target = (Target *)p; InterlockedIncrement(&target->enters);
  FORMATETC format = {CF_HDROP, NULL, DVASPECT_CONTENT, -1, TYMED_HGLOBAL};
  STGMEDIUM medium = {0};
  if (SUCCEEDED(d->lpVtbl->GetData(d, &format, &medium))) {
    HDROP drop = (HDROP)medium.hGlobal; wchar_t path[MAX_PATH] = {0};
    if (DragQueryFileW(drop, 0xffffffffu, NULL, 0) == 1 &&
        DragQueryFileW(drop, 0, path, MAX_PATH) > 0 &&
        _wcsicmp(path, L"C:\\tmp\\a.txt") == 0) target->payload_ok = 1;
    ReleaseStgMedium(&medium);
  }
  *effect = DROPEFFECT_COPY; return S_OK;
}
static HRESULT STDMETHODCALLTYPE over(IDropTarget *p, DWORD keys, POINTL pt, DWORD *effect) {
  (void)p; (void)keys; (void)pt; *effect = DROPEFFECT_COPY; return S_OK;
}
static HRESULT STDMETHODCALLTYPE leave(IDropTarget *p) { (void)p; return S_OK; }
static HRESULT STDMETHODCALLTYPE drop(IDropTarget *p, IDataObject *d, DWORD keys, POINTL pt, DWORD *effect) {
  (void)d; (void)keys; (void)pt; InterlockedIncrement(&((Target *)p)->drops); *effect = DROPEFFECT_COPY; return S_OK;
}
static IDropTargetVtbl target_vtbl = {
  (void *)query, (void *)addref, (void *)release, enter, over, leave, drop
};
static DWORD WINAPI release_mouse(void *unused) {
  (void)unused; Sleep(700); INPUT up = {0}; up.type = INPUT_MOUSE; up.mi.dwFlags = MOUSEEVENTF_LEFTUP;
  SendInput(1, &up, sizeof(up)); return 0;
}
static LRESULT CALLBACK window_proc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp) {
  return DefWindowProcW(hwnd, msg, wp, lp);
}
int main(void) {
  if (FAILED(OleInitialize(NULL))) return 1;
  WNDCLASSW wc = {0}; wc.lpfnWndProc = window_proc; wc.hInstance = GetModuleHandleW(NULL);
  wc.lpszClassName = L"NytrixDropTargetRegression"; RegisterClassW(&wc);
  HWND hwnd = CreateWindowW(wc.lpszClassName, L"Drop target", WS_OVERLAPPEDWINDOW | WS_VISIBLE,
                            100, 100, 300, 200, NULL, NULL, wc.hInstance, NULL);
  if (!hwnd) return 2;
  Target target = {0}; target.iface.lpVtbl = &target_vtbl; target.refs = 1;
  if (FAILED(RegisterDragDrop(hwnd, &target.iface))) return 3;
  SetCursorPos(150, 150);
  INPUT down = {0}; down.type = INPUT_MOUSE; down.mi.dwFlags = MOUSEEVENTF_LEFTDOWN;
  SendInput(1, &down, sizeof(down));
  if (!CreateThread(NULL, 0, release_mouse, NULL, 0, NULL)) return 4;
  DWORD effect = DROPEFFECT_NONE;
  HRESULT hr = nytrix_ole_file_drag(hwnd, "file:///C:/tmp/a.txt", &effect);
  RevokeDragDrop(hwnd); DestroyWindow(hwnd); OleUninitialize();
  if (FAILED(hr) || effect != DROPEFFECT_COPY || target.enters < 1 || target.drops < 1 || !target.payload_ok) {
    fprintf(stderr, "OLE drop failed: hr=%lx effect=%lu enter=%ld drop=%ld payload=%ld\n",
            (long)hr, (unsigned long)effect, (long)target.enters, (long)target.drops, (long)target.payload_ok);
    return 5;
  }
  return 0;
}
'''


def main():
    cc = shutil.which("x86_64-w64-mingw32-gcc")
    wine = shutil.which("wine")
    xvfb = shutil.which("xvfb-run")
    if not cc or not wine or not xvfb:
        print("Win32 OLE accepted-drop regression skipped (MinGW, Wine, and Xvfb are required)")
        return 0

    root = Path(__file__).resolve().parents[4]
    with tempfile.TemporaryDirectory(prefix="ny-win32-drop-target-") as temp:
        source = Path(temp) / "drop.c"
        exe = Path(temp) / "drop.exe"
        source.write_text(SOURCE)
        subprocess.run([cc, "-std=c11", "-Wall", "-Wextra", "-Werror",
                        "-I", str(root), str(source), "-lole32", "-luuid",
                        "-lshell32", "-o", str(exe)], check=True, timeout=20)
        subprocess.run([xvfb, "-a", wine, str(exe)], check=True, timeout=20,
                       env={**os.environ, "WINEDEBUG": "-all"})
    print("Win32 OLE target accepted the drag and read the expected CF_HDROP path under Wine")
    return 0


if __name__ == "__main__":
    sys.exit(main())
