#!/usr/bin/env python3
"""Exercise Win32 UI Automation properties, focus, TogglePattern, and action routing."""
from pathlib import Path
import os
import shutil
import subprocess
import sys
import tempfile


def main():
    native_windows = sys.platform == "win32"
    cc = (shutil.which("cl") if native_windows else None) or shutil.which("x86_64-w64-mingw32-gcc")
    wine = shutil.which("wine")
    if not cc or (not native_windows and not wine):
        if os.environ.get("NYTRIX_REQUIRE_NATIVE_UIA_CLIENT") == "1":
            raise RuntimeError("native Windows UIA client compiler/runtime is unavailable")
        if native_windows:
            print("Native Win32 UI Automation client skipped (Visual C++ is required)")
        else:
            print("Win32 UI Automation provider regression skipped (MinGW and Wine are required)")
        return 0

    root = Path(__file__).resolve().parents[4]
    with tempfile.TemporaryDirectory(prefix="ny-win32-uia-") as temp:
        source = Path(temp) / "uia.c"
        exe = Path(temp) / "uia.exe"
        source.write_text(r'''#include <assert.h>
#include <wchar.h>
#define COBJMACROS
#include "core/os/ui/window/platform/win32/uia_provider.h"
static LRESULT CALLBACK window_proc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp) {
  return DefWindowProcW(hwnd, msg, wp, lp);
}
int main(void) {
  OleInitialize(NULL);
  WNDCLASSW wc = {0};
  wc.lpfnWndProc = window_proc;
  wc.hInstance = GetModuleHandleW(NULL);
  wc.lpszClassName = L"NytrixUiaProviderRegression";
  RegisterClassW(&wc);
  HWND hwnd = CreateWindowExW(0, wc.lpszClassName, L"UIA test", WS_OVERLAPPED,
                              0, 0, 10, 10, NULL, NULL, wc.hInstance, NULL);
  if (!hwnd || !nytrix_uia_attach(hwnd)) return 11;
  if (!nytrix_uia_add_node(hwnd, "check", "", "checkbox", "Enabled", "",
                           1, 2, 3, 4, 0, 1, NY_UIA_CHECKED | NY_UIA_FOCUSED,
                           NY_UIA_ACTIVATE)) return 1;
  NyUiaElement *element = ny_uia_new(hwnd, 0);
  if (!element) return 2;
  VARIANT property;
  VariantInit(&property);
  if (ny_uia_property(&element->simple, UIA_ControlTypePropertyId, &property) != S_OK ||
      property.vt != VT_I4 || property.lVal != UIA_CheckBoxControlTypeId) return 8;
  VariantClear(&property);
  if (ny_uia_property(&element->simple, UIA_NamePropertyId, &property) != S_OK ||
      property.vt != VT_BSTR || wcscmp(property.bstrVal, L"Enabled")) return 9;
  VariantClear(&property);
  if (ny_uia_property(&element->simple, UIA_ToggleToggleStatePropertyId, &property) != S_OK ||
      property.vt != VT_I4 || property.lVal != ToggleState_On) return 10;
  VariantClear(&property);
  if (ny_uia_property(&element->simple, UIA_IsOffscreenPropertyId, &property) != S_OK ||
      property.vt != VT_BOOL || property.boolVal != VARIANT_TRUE) return 30;
  VariantClear(&property);
  IUnknown *unknown = NULL;
  if (ny_uia_pattern(&element->simple, UIA_TogglePatternId, &unknown) != S_OK || !unknown) return 3;
  IToggleProvider *toggle = (IToggleProvider *)unknown;
  enum ToggleState state = ToggleState_Off;
  if (toggle->lpVtbl->get_ToggleState(toggle, &state) != S_OK || state != ToggleState_On) return 4;
  if (toggle->lpVtbl->Toggle(toggle) != S_OK) return 5;
  char id[32] = {0}, action[32] = {0}, value[32] = {0};
  if (nytrix_uia_pop_action(hwnd, id, sizeof(id), action, sizeof(action), value, sizeof(value)) != 1) return 6;
  if (strcmp(id, "check") || strcmp(action, "activate")) return 7;
  if (!nytrix_uia_add_node(hwnd, "text", "", "textbox", "Input", "old",
                           1, 2, 3, 4, 0, 0, 0, NY_UIA_SET_VALUE)) return 17;
  if (!nytrix_uia_add_node(hwnd, "range", "", "slider", "Level", "0.5",
                           1, 2, 3, 4, 0, 1, 0, NY_UIA_SET_VALUE)) return 18;
  if (!nytrix_uia_add_node(hwnd, "invoke", "", "button", "Run", "",
                           1, 2, 3, 4, 0, 0, 0, NY_UIA_ACTIVATE)) return 19;
  NyUiaElement *text_element = ny_uia_new(hwnd, 1);
  IUnknown *value_unknown = NULL;
  if (!text_element || ny_uia_pattern(&text_element->simple, UIA_ValuePatternId, &value_unknown) != S_OK || !value_unknown) return 20;
  IValueProvider *value_provider = (IValueProvider *)value_unknown;
  BSTR text_value = NULL;
  if (value_provider->lpVtbl->get_Value(value_provider, &text_value) != S_OK || wcscmp(text_value, L"old")) return 21;
  SysFreeString(text_value);
  if (value_provider->lpVtbl->SetValue(value_provider, L"new text") != S_OK ||
      nytrix_uia_pop_action(hwnd, id, sizeof(id), action, sizeof(action), value, sizeof(value)) != 1 ||
      strcmp(id, "text") || strcmp(action, "set_value") || strcmp(value, "new text")) return 22;
  value_provider->lpVtbl->Release(value_provider);
  ny_uia_release(text_element);
  NyUiaElement *range_element = ny_uia_new(hwnd, 2);
  IUnknown *range_unknown = NULL;
  if (!range_element || ny_uia_pattern(&range_element->simple, UIA_RangeValuePatternId, &range_unknown) != S_OK || !range_unknown) return 23;
  IRangeValueProvider *range_provider = (IRangeValueProvider *)range_unknown;
  double range_value = 0, range_min = 0, range_max = 0;
  if (range_provider->lpVtbl->get_Value(range_provider, &range_value) != S_OK || range_value != 0.5 ||
      range_provider->lpVtbl->get_Minimum(range_provider, &range_min) != S_OK || range_min != 0 ||
      range_provider->lpVtbl->get_Maximum(range_provider, &range_max) != S_OK || range_max != 1 ||
      range_provider->lpVtbl->SetValue(range_provider, 2.0) != (HRESULT)UIA_E_INVALIDOPERATION ||
      range_provider->lpVtbl->SetValue(range_provider, 0.75) != S_OK ||
      nytrix_uia_pop_action(hwnd, id, sizeof(id), action, sizeof(action), value, sizeof(value)) != 1 ||
      strcmp(id, "range") || strcmp(action, "set_value") || strcmp(value, "0.75")) return 24;
  range_provider->lpVtbl->Release(range_provider);
  ny_uia_release(range_element);
  NyUiaElement *invoke_element = ny_uia_new(hwnd, 3);
  IUnknown *invoke_unknown = NULL;
  if (!invoke_element || ny_uia_pattern(&invoke_element->simple, UIA_InvokePatternId, &invoke_unknown) != S_OK || !invoke_unknown) return 25;
  IInvokeProvider *invoke_provider = (IInvokeProvider *)invoke_unknown;
  if (invoke_provider->lpVtbl->Invoke(invoke_provider) != S_OK ||
      nytrix_uia_pop_action(hwnd, id, sizeof(id), action, sizeof(action), value, sizeof(value)) != 1 ||
      strcmp(id, "invoke") || strcmp(action, "activate")) return 26;
  invoke_provider->lpVtbl->Release(invoke_provider);
  ny_uia_release(invoke_element);
  if (!nytrix_uia_add_node(hwnd, "progress", "", "progressbar", "Loading", "0.625",
                           1, 2, 3, 4, 0, 1, 0, 0)) return 27;
  NyUiaElement *progress_element = ny_uia_new(hwnd, 4);
  IUnknown *progress_unknown = NULL;
  if (!progress_element || ny_uia_pattern(&progress_element->simple, UIA_RangeValuePatternId,
                                           &progress_unknown) != S_OK || !progress_unknown) return 28;
  IRangeValueProvider *progress_provider = (IRangeValueProvider *)progress_unknown;
  WINBOOL readonly = FALSE;
  range_value = 0; range_min = -1; range_max = -1;
  if (progress_provider->lpVtbl->get_Value(progress_provider, &range_value) != S_OK || range_value != 0.625 ||
      progress_provider->lpVtbl->get_Minimum(progress_provider, &range_min) != S_OK || range_min != 0 ||
      progress_provider->lpVtbl->get_Maximum(progress_provider, &range_max) != S_OK || range_max != 1 ||
      progress_provider->lpVtbl->get_IsReadOnly(progress_provider, &readonly) != S_OK || !readonly ||
      progress_provider->lpVtbl->SetValue(progress_provider, 0.75) != (HRESULT)UIA_E_INVALIDOPERATION) return 29;
  progress_provider->lpVtbl->Release(progress_provider);
  ny_uia_release(progress_element);
  if (FAILED(nytrix_uia_notify(hwnd))) return 13;
  if (!SendMessageW(hwnd, WM_GETOBJECT, 0, UiaRootObjectId)) return 12;
  /* Exercise the published HWND through the same COM client API used by
     Windows assistive technology, rather than only calling provider methods. */
  IUIAutomation *automation = NULL;
  if (FAILED(CoCreateInstance(&CLSID_CUIAutomation, NULL, CLSCTX_INPROC_SERVER,
                              &IID_IUIAutomation, (void **)&automation)) ||
      !automation) return 31;
  IUIAutomationElement *automation_root = NULL;
  if (FAILED(IUIAutomation_ElementFromHandle(automation, hwnd,
                                             &automation_root)) ||
      !automation_root) return 32;
  BSTR automation_name = NULL;
  if (FAILED(IUIAutomationElement_get_CurrentName(automation_root,
                                                   &automation_name)) ||
      !automation_name || wcscmp(automation_name, L"UIA test")) return 33;
  SysFreeString(automation_name);
  IUIAutomationCondition *all = NULL;
  IUIAutomationElement *automation_check = NULL;
  if (FAILED(IUIAutomation_CreateTrueCondition(automation, &all)) || !all ||
      FAILED(IUIAutomationElement_FindFirst(automation_root, TreeScope_Children,
                                             all, &automation_check)) ||
      !automation_check) return 34;
  BSTR check_name = NULL;
  CONTROLTYPEID check_type = 0;
  if (FAILED(IUIAutomationElement_get_CurrentName(automation_check,
                                                   &check_name)) ||
      !check_name || wcscmp(check_name, L"Enabled") ||
      FAILED(IUIAutomationElement_get_CurrentControlType(automation_check,
                                                          &check_type)) ||
      check_type != UIA_CheckBoxControlTypeId) return 35;
  SysFreeString(check_name);
  IUIAutomationTogglePattern *automation_toggle = NULL;
  HRESULT toggle_hr = IUIAutomationElement_GetCurrentPatternAs(automation_check,
      UIA_TogglePatternId, &IID_IUIAutomationTogglePattern,
      (void **)&automation_toggle);
  BOOL under_wine = GetProcAddress(GetModuleHandleW(L"ntdll.dll"),
                                   "wine_get_version") != NULL;
  if (FAILED(toggle_hr) || !automation_toggle) {
    if (!under_wine) return 36;
    fprintf(stderr, "Wine UIA client TogglePattern result: 0x%08lx\n",
            (unsigned long)toggle_hr);
  } else {
    if (FAILED(IUIAutomationTogglePattern_Toggle(automation_toggle)) ||
        nytrix_uia_pop_action(hwnd, id, sizeof(id), action, sizeof(action),
                              value, sizeof(value)) != 1 ||
        strcmp(id, "check") || strcmp(action, "activate")) return 37;
    IUIAutomationTogglePattern_Release(automation_toggle);
  }
  IUIAutomationElement_Release(automation_check);
  IUIAutomationCondition_Release(all);
  IUIAutomationElement_Release(automation_root);
  IUIAutomation_Release(automation);
  toggle->lpVtbl->Release(toggle);
  ny_uia_release(element);
  NyUiaWindow *window = ny_uia_window(hwnd, FALSE);
  if (!window || strcmp(window->last_focus_id, "check")) return 14;
  nytrix_uia_clear(hwnd);
  if (!nytrix_uia_add_node(hwnd, "button", "", "button", "Continue", "",
                           1, 2, 3, 4, 0, 0, NY_UIA_FOCUSED, NY_UIA_ACTIVATE)) return 15;
  if (FAILED(nytrix_uia_notify(hwnd)) || strcmp(window->last_focus_id, "button")) return 16;
  nytrix_uia_detach(hwnd);
  DestroyWindow(hwnd);
  OleUninitialize();
  return 0;
}
''')
        if native_windows:
            subprocess.run([cc, "/nologo", "/std:c11", "/W3",
                            "/D_CRT_SECURE_NO_WARNINGS", "/I", str(root),
                            str(source), "/Fe:" + str(exe),
                            "uiautomationcore.lib", "oleaut32.lib", "ole32.lib",
                            "uuid.lib", "comctl32.lib"],
                           check=True, timeout=20)
            subprocess.run([str(exe)], check=True, timeout=10)
        else:
            subprocess.run([cc, "-std=c11", "-Wall", "-Wextra", "-Werror",
                            "-I", str(root), str(source), "-luiautomationcore",
                            "-loleaut32", "-lole32", "-luuid", "-lcomctl32",
                            "-o", str(exe)], check=True, timeout=20)
            subprocess.run([wine, str(exe)], check=True, timeout=10,
                           env={**os.environ, "WINEDEBUG": "-all"})
    print("Win32 UI Automation client hierarchy/properties and provider Invoke, Toggle, Value, writable/read-only RangeValue, offscreen state, focus, and action routing passed")
    return 0


if __name__ == "__main__":
    sys.exit(main())
