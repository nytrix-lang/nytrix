#ifndef NYTRIX_WIN32_UIA_PROVIDER_H
#define NYTRIX_WIN32_UIA_PROVIDER_H

#include <windows.h>
#include <commctrl.h>
#include <uiautomation.h>
#include <oleauto.h>
#include <stdlib.h>
#include <string.h>
#include <stdio.h>

#define NY_UIA_WINDOWS 24
#define NY_UIA_NODES 512
#define NY_UIA_ACTIONS 32
#define NY_UIA_ID 256
#define NY_UIA_TEXT 512
#define NY_UIA_ACTIVATE 1u
#define NY_UIA_FOCUS 2u
#define NY_UIA_SET_VALUE 4u
#define NY_UIA_INCREMENT 8u
#define NY_UIA_DECREMENT 16u
#define NY_UIA_DISABLED 1u
#define NY_UIA_FOCUSED 2u
#define NY_UIA_CHECKED 4u
#define NY_UIA_SELECTED 8u
#define NY_UIA_EXPANDED 16u
#define NY_UIA_PRESSED 32u

typedef struct NyUiaNode {
  char id[NY_UIA_ID];
  char role[48];
  char name[NY_UIA_TEXT];
  char value[NY_UIA_TEXT];
  int parent;
  double x, y, w, h, min, max;
  unsigned state, actions;
} NyUiaNode;

typedef struct NyUiaAction {
  char id[NY_UIA_ID];
  char action[32];
  char value[NY_UIA_TEXT];
} NyUiaAction;

typedef struct NyUiaWindow {
  HWND hwnd;
  unsigned generation;
  int count, action_head, action_count;
  char last_focus_id[NY_UIA_ID];
  NyUiaNode nodes[NY_UIA_NODES];
  NyUiaAction actions[NY_UIA_ACTIONS];
  IRawElementProviderSimple *root;
} NyUiaWindow;

typedef struct NyUiaElement {
  IRawElementProviderSimple simple;
  IRawElementProviderFragment fragment;
  IRawElementProviderFragmentRoot fragment_root;
  IInvokeProvider invoke;
  IToggleProvider toggle;
  IValueProvider value;
  IRangeValueProvider range;
  LONG refs;
  HWND hwnd;
  int node;
  unsigned generation;
} NyUiaElement;

static NyUiaWindow ny_uia_windows[NY_UIA_WINDOWS];
static LRESULT CALLBACK ny_uia_subclass(HWND, UINT, WPARAM, LPARAM, UINT_PTR, DWORD_PTR);
static NyUiaWindow *ny_uia_window(HWND hwnd, BOOL create);
static NyUiaElement *ny_uia_new(HWND hwnd, int node);

static NyUiaWindow *ny_uia_window(HWND hwnd, BOOL create) {
  int free_slot = -1;
  for (int i = 0; i < NY_UIA_WINDOWS; ++i) {
    if (ny_uia_windows[i].hwnd == hwnd) return &ny_uia_windows[i];
    if (!ny_uia_windows[i].hwnd && free_slot < 0) free_slot = i;
  }
  if (!create || free_slot < 0) return NULL;
  memset(&ny_uia_windows[free_slot], 0, sizeof(ny_uia_windows[free_slot]));
  ny_uia_windows[free_slot].hwnd = hwnd;
  ny_uia_windows[free_slot].generation = 1;
  return &ny_uia_windows[free_slot];
}

static int ny_uia_find(NyUiaWindow *w, const char *id) {
  if (!w || !id) return -1;
  for (int i = 0; i < w->count; ++i)
    if (strcmp(w->nodes[i].id, id) == 0) return i;
  return -1;
}

static unsigned ny_uia_role_id(const char *role) {
  if (!strcmp(role, "button")) return UIA_ButtonControlTypeId;
  if (!strcmp(role, "checkbox")) return UIA_CheckBoxControlTypeId;
  if (!strcmp(role, "radio")) return UIA_RadioButtonControlTypeId;
  if (!strcmp(role, "switch")) return UIA_CheckBoxControlTypeId;
  if (!strcmp(role, "slider")) return UIA_SliderControlTypeId;
  if (!strcmp(role, "spinbutton")) return UIA_SpinnerControlTypeId;
  if (!strcmp(role, "textbox")) return UIA_EditControlTypeId;
  if (!strcmp(role, "combobox")) return UIA_ComboBoxControlTypeId;
  if (!strcmp(role, "menuitem")) return UIA_MenuItemControlTypeId;
  if (!strcmp(role, "progressbar")) return UIA_ProgressBarControlTypeId;
  if (!strcmp(role, "tab")) return UIA_TabItemControlTypeId;
  if (!strcmp(role, "treeitem")) return UIA_TreeItemControlTypeId;
  if (!strcmp(role, "option")) return UIA_ListItemControlTypeId;
  if (!strcmp(role, "window")) return UIA_WindowControlTypeId;
  if (!strcmp(role, "application")) return UIA_PaneControlTypeId;
  return UIA_GroupControlTypeId;
}

static int ny_uia_sibling(NyUiaWindow *w, int index, int direction) {
  if (!w || index < 0 || index >= w->count) return -1;
  int parent = w->nodes[index].parent;
  for (int i = index + direction; i >= 0 && i < w->count; i += direction)
    if (w->nodes[i].parent == parent) return i;
  return -1;
}

static void ny_uia_bounds(HWND hwnd, int node, struct UiaRect *r) {
  RECT client = {0};
  POINT p = {0, 0};
  NyUiaWindow *w = ny_uia_window(hwnd, FALSE);
  if (!r) return;
  if (node < 0 || !w || node >= w->count) {
    if (GetClientRect(hwnd, &client)) {
      p.x = client.left; p.y = client.top; ClientToScreen(hwnd, &p);
      r->left = p.x; r->top = p.y;
      r->width = client.right - client.left; r->height = client.bottom - client.top;
    } else *r = (struct UiaRect){0, 0, 0, 0};
    return;
  }
  NyUiaNode *n = &w->nodes[node];
  p.x = (LONG)n->x; p.y = (LONG)n->y;
  ClientToScreen(hwnd, &p);
  r->left = p.x; r->top = p.y; r->width = n->w; r->height = n->h;
}

static HRESULT ny_uia_queue(HWND hwnd, int node, const char *action, const char *value) {
  NyUiaWindow *w = ny_uia_window(hwnd, FALSE);
  if (!w || node < 0 || node >= w->count || !action) return UIA_E_ELEMENTNOTAVAILABLE;
  NyUiaNode *n = &w->nodes[node];
  unsigned bit = !strcmp(action, "activate") ? NY_UIA_ACTIVATE :
                 !strcmp(action, "focus") ? NY_UIA_FOCUS :
                 !strcmp(action, "set_value") ? NY_UIA_SET_VALUE :
                 !strcmp(action, "increment") ? NY_UIA_INCREMENT :
                 !strcmp(action, "decrement") ? NY_UIA_DECREMENT : 0;
  if (!bit || !(n->actions & bit) || (n->state & NY_UIA_DISABLED)) return UIA_E_NOTSUPPORTED;
  if (w->action_count >= NY_UIA_ACTIONS) return E_OUTOFMEMORY;
  int at = (w->action_head + w->action_count) % NY_UIA_ACTIONS;
  NyUiaAction *a = &w->actions[at];
  strncpy(a->id, n->id, sizeof(a->id) - 1);
  strncpy(a->action, action, sizeof(a->action) - 1);
  if (value) strncpy(a->value, value, sizeof(a->value) - 1);
  ++w->action_count;
  PostMessageW(hwnd, WM_NULL, 0, 0);
  return S_OK;
}

static HRESULT STDMETHODCALLTYPE ny_uia_qi_simple(IRawElementProviderSimple *, REFIID, void **);
static HRESULT STDMETHODCALLTYPE ny_uia_qi_fragment(IRawElementProviderFragment *, REFIID, void **);
static HRESULT STDMETHODCALLTYPE ny_uia_qi_root(IRawElementProviderFragmentRoot *, REFIID, void **);
static HRESULT STDMETHODCALLTYPE ny_uia_qi_invoke(IInvokeProvider *, REFIID, void **);
static HRESULT STDMETHODCALLTYPE ny_uia_qi_toggle(IToggleProvider *, REFIID, void **);
static HRESULT STDMETHODCALLTYPE ny_uia_qi_value(IValueProvider *, REFIID, void **);
static HRESULT STDMETHODCALLTYPE ny_uia_qi_range(IRangeValueProvider *, REFIID, void **);
static ULONG STDMETHODCALLTYPE ny_uia_addref_simple(IRawElementProviderSimple *);
static ULONG STDMETHODCALLTYPE ny_uia_addref_fragment(IRawElementProviderFragment *);
static ULONG STDMETHODCALLTYPE ny_uia_addref_root(IRawElementProviderFragmentRoot *);
static ULONG STDMETHODCALLTYPE ny_uia_addref_invoke(IInvokeProvider *);
static ULONG STDMETHODCALLTYPE ny_uia_addref_value(IValueProvider *);
static ULONG STDMETHODCALLTYPE ny_uia_addref_range(IRangeValueProvider *);
static ULONG STDMETHODCALLTYPE ny_uia_release_simple(IRawElementProviderSimple *);
static ULONG STDMETHODCALLTYPE ny_uia_release_fragment(IRawElementProviderFragment *);
static ULONG STDMETHODCALLTYPE ny_uia_release_root(IRawElementProviderFragmentRoot *);
static ULONG STDMETHODCALLTYPE ny_uia_release_invoke(IInvokeProvider *);
static ULONG STDMETHODCALLTYPE ny_uia_addref_toggle(IToggleProvider *);
static ULONG STDMETHODCALLTYPE ny_uia_release_toggle(IToggleProvider *);
static ULONG STDMETHODCALLTYPE ny_uia_release_value(IValueProvider *);
static ULONG STDMETHODCALLTYPE ny_uia_release_range(IRangeValueProvider *);
static HRESULT STDMETHODCALLTYPE ny_uia_options(IRawElementProviderSimple *, enum ProviderOptions *);
static HRESULT STDMETHODCALLTYPE ny_uia_pattern(IRawElementProviderSimple *, PATTERNID, IUnknown **);
static HRESULT STDMETHODCALLTYPE ny_uia_property(IRawElementProviderSimple *, PROPERTYID, VARIANT *);
static HRESULT STDMETHODCALLTYPE ny_uia_host(IRawElementProviderSimple *, IRawElementProviderSimple **);
static HRESULT STDMETHODCALLTYPE ny_uia_navigate(IRawElementProviderFragment *, enum NavigateDirection, IRawElementProviderFragment **);
static HRESULT STDMETHODCALLTYPE ny_uia_runtime_id(IRawElementProviderFragment *, SAFEARRAY **);
static HRESULT STDMETHODCALLTYPE ny_uia_rect(IRawElementProviderFragment *, struct UiaRect *);
static HRESULT STDMETHODCALLTYPE ny_uia_embedded(IRawElementProviderFragment *, SAFEARRAY **);
static HRESULT STDMETHODCALLTYPE ny_uia_focus(IRawElementProviderFragment *);
static HRESULT STDMETHODCALLTYPE ny_uia_fragment_root(IRawElementProviderFragment *, IRawElementProviderFragmentRoot **);
static HRESULT STDMETHODCALLTYPE ny_uia_point(IRawElementProviderFragmentRoot *, double, double, IRawElementProviderFragment **);
static HRESULT STDMETHODCALLTYPE ny_uia_get_focus(IRawElementProviderFragmentRoot *, IRawElementProviderFragment **);
static HRESULT STDMETHODCALLTYPE ny_uia_invoke(IInvokeProvider *);
static HRESULT STDMETHODCALLTYPE ny_uia_toggle(IToggleProvider *);
static HRESULT STDMETHODCALLTYPE ny_uia_toggle_state(IToggleProvider *, enum ToggleState *);
static HRESULT STDMETHODCALLTYPE ny_uia_value_set(IValueProvider *, LPCWSTR);
static HRESULT STDMETHODCALLTYPE ny_uia_value_get(IValueProvider *, BSTR *);
static HRESULT STDMETHODCALLTYPE ny_uia_value_readonly(IValueProvider *, WINBOOL *);
static HRESULT STDMETHODCALLTYPE ny_uia_range_set(IRangeValueProvider *, double);
static HRESULT STDMETHODCALLTYPE ny_uia_range_get(IRangeValueProvider *, double *);
static HRESULT STDMETHODCALLTYPE ny_uia_range_readonly(IRangeValueProvider *, WINBOOL *);
static HRESULT STDMETHODCALLTYPE ny_uia_range_max(IRangeValueProvider *, double *);
static HRESULT STDMETHODCALLTYPE ny_uia_range_min(IRangeValueProvider *, double *);
static HRESULT STDMETHODCALLTYPE ny_uia_range_large(IRangeValueProvider *, double *);
static HRESULT STDMETHODCALLTYPE ny_uia_range_small(IRangeValueProvider *, double *);

static IRawElementProviderSimpleVtbl ny_uia_simple_vtbl = {
  ny_uia_qi_simple, ny_uia_addref_simple, ny_uia_release_simple,
  ny_uia_options, ny_uia_pattern, ny_uia_property, ny_uia_host};
static IRawElementProviderFragmentVtbl ny_uia_fragment_vtbl = {
  ny_uia_qi_fragment, ny_uia_addref_fragment, ny_uia_release_fragment,
  ny_uia_navigate, ny_uia_runtime_id, ny_uia_rect, ny_uia_embedded,
  ny_uia_focus, ny_uia_fragment_root};
static IRawElementProviderFragmentRootVtbl ny_uia_root_vtbl = {
  ny_uia_qi_root, ny_uia_addref_root, ny_uia_release_root,
  ny_uia_point, ny_uia_get_focus};
static IInvokeProviderVtbl ny_uia_invoke_vtbl = {
  ny_uia_qi_invoke, ny_uia_addref_invoke, ny_uia_release_invoke, ny_uia_invoke};
static IToggleProviderVtbl ny_uia_toggle_vtbl = {
  ny_uia_qi_toggle, ny_uia_addref_toggle, ny_uia_release_toggle,
  ny_uia_toggle, ny_uia_toggle_state};
static IValueProviderVtbl ny_uia_value_vtbl = {
  ny_uia_qi_value, ny_uia_addref_value, ny_uia_release_value,
  ny_uia_value_set, ny_uia_value_get, ny_uia_value_readonly};
static IRangeValueProviderVtbl ny_uia_range_vtbl = {
  ny_uia_qi_range, ny_uia_addref_range, ny_uia_release_range,
  ny_uia_range_set, ny_uia_range_get, ny_uia_range_readonly,
  ny_uia_range_max, ny_uia_range_min, ny_uia_range_large, ny_uia_range_small};

#define NY_UIA_OWNER(type, field, ptr) ((NyUiaElement *)((char *)(ptr) - offsetof(NyUiaElement, field)))
#define NY_UIA_VALID(e) (ny_uia_window((e)->hwnd, FALSE) && (e)->generation == ny_uia_window((e)->hwnd, FALSE)->generation)

static HRESULT ny_uia_qi(NyUiaElement *e, REFIID iid, void **out) {
  if (!out) return E_POINTER;
  *out = NULL;
  if (IsEqualIID(iid, &IID_IUnknown) || IsEqualIID(iid, &IID_IRawElementProviderSimple))
    *out = &e->simple;
  else if (IsEqualIID(iid, &IID_IRawElementProviderFragment))
    *out = &e->fragment;
  else if (e->node < 0 && IsEqualIID(iid, &IID_IRawElementProviderFragmentRoot))
    *out = &e->fragment_root;
  else if (e->node >= 0 && NY_UIA_VALID(e)) {
    NyUiaNode *n = &ny_uia_window(e->hwnd, FALSE)->nodes[e->node];
    if ((n->actions & NY_UIA_ACTIVATE) && IsEqualIID(iid, &IID_IInvokeProvider))
      *out = &e->invoke;
    else if ((!strcmp(n->role, "checkbox") || !strcmp(n->role, "radio") || !strcmp(n->role, "switch")) &&
             (n->actions & NY_UIA_ACTIVATE) && IsEqualIID(iid, &IID_IToggleProvider))
      *out = &e->toggle;
    else if (!strcmp(n->role, "textbox") && (n->actions & NY_UIA_SET_VALUE) && IsEqualIID(iid, &IID_IValueProvider))
      *out = &e->value;
    else if ((!strcmp(n->role, "progressbar") ||
              ((!strcmp(n->role, "slider") || !strcmp(n->role, "spinbutton")) &&
               (n->actions & NY_UIA_SET_VALUE))) && IsEqualIID(iid, &IID_IRangeValueProvider))
      *out = &e->range;
  }
  if (!*out) return E_NOINTERFACE;
  InterlockedIncrement(&e->refs);
  return S_OK;
}
static HRESULT STDMETHODCALLTYPE ny_uia_qi_simple(IRawElementProviderSimple *p, REFIID i, void **o) { return ny_uia_qi(NY_UIA_OWNER(NyUiaElement, simple, p), i, o); }
static HRESULT STDMETHODCALLTYPE ny_uia_qi_fragment(IRawElementProviderFragment *p, REFIID i, void **o) { return ny_uia_qi(NY_UIA_OWNER(NyUiaElement, fragment, p), i, o); }
static HRESULT STDMETHODCALLTYPE ny_uia_qi_root(IRawElementProviderFragmentRoot *p, REFIID i, void **o) { return ny_uia_qi(NY_UIA_OWNER(NyUiaElement, fragment_root, p), i, o); }
static HRESULT STDMETHODCALLTYPE ny_uia_qi_invoke(IInvokeProvider *p, REFIID i, void **o) { return ny_uia_qi(NY_UIA_OWNER(NyUiaElement, invoke, p), i, o); }
static HRESULT STDMETHODCALLTYPE ny_uia_qi_toggle(IToggleProvider *p, REFIID i, void **o) { return ny_uia_qi(NY_UIA_OWNER(NyUiaElement, toggle, p), i, o); }
static HRESULT STDMETHODCALLTYPE ny_uia_qi_value(IValueProvider *p, REFIID i, void **o) { return ny_uia_qi(NY_UIA_OWNER(NyUiaElement, value, p), i, o); }
static HRESULT STDMETHODCALLTYPE ny_uia_qi_range(IRangeValueProvider *p, REFIID i, void **o) { return ny_uia_qi(NY_UIA_OWNER(NyUiaElement, range, p), i, o); }
#undef NY_UIA_OWNER

static ULONG ny_uia_addref(NyUiaElement *e) { return (ULONG)InterlockedIncrement(&e->refs); }
static ULONG ny_uia_release(NyUiaElement *e) {
  LONG n = InterlockedDecrement(&e->refs);
  if (!n) HeapFree(GetProcessHeap(), 0, e);
  return (ULONG)n;
}
#define NY_UIA_REF(name, type, field) \
  static ULONG STDMETHODCALLTYPE ny_uia_addref_##name(type *p) { \
    return ny_uia_addref((NyUiaElement *)((char *)p - offsetof(NyUiaElement, field))); \
  } \
  static ULONG STDMETHODCALLTYPE ny_uia_release_##name(type *p) { \
    return ny_uia_release((NyUiaElement *)((char *)p - offsetof(NyUiaElement, field))); \
  }
NY_UIA_REF(simple, IRawElementProviderSimple, simple)
NY_UIA_REF(fragment, IRawElementProviderFragment, fragment)
NY_UIA_REF(root, IRawElementProviderFragmentRoot, fragment_root)
NY_UIA_REF(invoke, IInvokeProvider, invoke)
NY_UIA_REF(toggle, IToggleProvider, toggle)
NY_UIA_REF(value, IValueProvider, value)
NY_UIA_REF(range, IRangeValueProvider, range)
#undef NY_UIA_REF

static NyUiaElement *ny_uia_new(HWND hwnd, int node) {
  NyUiaWindow *w = ny_uia_window(hwnd, FALSE);
  if (!w || node >= w->count) return NULL;
  NyUiaElement *e = (NyUiaElement *)HeapAlloc(GetProcessHeap(), HEAP_ZERO_MEMORY, sizeof(*e));
  if (!e) return NULL;
  e->simple.lpVtbl = &ny_uia_simple_vtbl;
  e->fragment.lpVtbl = &ny_uia_fragment_vtbl;
  e->fragment_root.lpVtbl = &ny_uia_root_vtbl;
  e->invoke.lpVtbl = &ny_uia_invoke_vtbl;
  e->toggle.lpVtbl = &ny_uia_toggle_vtbl;
  e->value.lpVtbl = &ny_uia_value_vtbl;
  e->range.lpVtbl = &ny_uia_range_vtbl;
  e->refs = 1; e->hwnd = hwnd; e->node = node; e->generation = w->generation;
  return e;
}

static NyUiaElement *ny_uia_from_simple(IRawElementProviderSimple *p) { return (NyUiaElement *)((char *)p - offsetof(NyUiaElement, simple)); }
static NyUiaElement *ny_uia_from_fragment(IRawElementProviderFragment *p) { return (NyUiaElement *)((char *)p - offsetof(NyUiaElement, fragment)); }
static NyUiaElement *ny_uia_from_root(IRawElementProviderFragmentRoot *p) { return (NyUiaElement *)((char *)p - offsetof(NyUiaElement, fragment_root)); }
static NyUiaElement *ny_uia_from_invoke(IInvokeProvider *p) { return (NyUiaElement *)((char *)p - offsetof(NyUiaElement, invoke)); }
static NyUiaElement *ny_uia_from_toggle(IToggleProvider *p) { return (NyUiaElement *)((char *)p - offsetof(NyUiaElement, toggle)); }
static NyUiaElement *ny_uia_from_value(IValueProvider *p) { return (NyUiaElement *)((char *)p - offsetof(NyUiaElement, value)); }
static NyUiaElement *ny_uia_from_range(IRangeValueProvider *p) { return (NyUiaElement *)((char *)p - offsetof(NyUiaElement, range)); }

static BOOL ny_uia_element_valid(NyUiaElement *e) {
  NyUiaWindow *w = e ? ny_uia_window(e->hwnd, FALSE) : NULL;
  return w && e->generation == w->generation && e->node < w->count;
}
static HRESULT STDMETHODCALLTYPE ny_uia_options(IRawElementProviderSimple *p, enum ProviderOptions *out) {
  (void)p;
  if (!out) return E_POINTER;
  *out = ProviderOptions_ServerSideProvider;
  return S_OK;
}
static HRESULT STDMETHODCALLTYPE ny_uia_pattern(IRawElementProviderSimple *p, PATTERNID id, IUnknown **out) {
  NyUiaElement *e = ny_uia_from_simple(p);
  if (!out) return E_POINTER;
  *out = NULL;
  if (!ny_uia_element_valid(e) || e->node < 0) return S_OK;
  NyUiaNode *n = &ny_uia_window(e->hwnd, FALSE)->nodes[e->node];
  if (id == UIA_InvokePatternId && (n->actions & NY_UIA_ACTIVATE)) *out = (IUnknown *)&e->invoke;
  else if (id == UIA_TogglePatternId && (n->actions & NY_UIA_ACTIVATE) &&
           (!strcmp(n->role, "checkbox") || !strcmp(n->role, "radio") || !strcmp(n->role, "switch")))
    *out = (IUnknown *)&e->toggle;
  else if (id == UIA_ValuePatternId && !strcmp(n->role, "textbox") && (n->actions & NY_UIA_SET_VALUE)) *out = (IUnknown *)&e->value;
  else if (id == UIA_RangeValuePatternId &&
           (!strcmp(n->role, "progressbar") ||
            ((!strcmp(n->role, "slider") || !strcmp(n->role, "spinbutton")) &&
             (n->actions & NY_UIA_SET_VALUE)))) *out = (IUnknown *)&e->range;
  if (*out) (*out)->lpVtbl->AddRef(*out);
  return S_OK;
}
static HRESULT STDMETHODCALLTYPE ny_uia_property(IRawElementProviderSimple *p, PROPERTYID id, VARIANT *out) {
  NyUiaElement *e = ny_uia_from_simple(p);
  if (!out) return E_POINTER;
  VariantInit(out);
  if (!ny_uia_element_valid(e)) return UIA_E_ELEMENTNOTAVAILABLE;
  NyUiaWindow *w = ny_uia_window(e->hwnd, FALSE);
  NyUiaNode *n = e->node >= 0 ? &w->nodes[e->node] : NULL;
  if (id == UIA_ControlTypePropertyId) { out->vt = VT_I4; out->lVal = n ? (LONG)ny_uia_role_id(n->role) : UIA_WindowControlTypeId; }
  else if (id == UIA_NamePropertyId) {
    char title[NY_UIA_TEXT] = {0};
    if (n) strncpy(title, n->name, sizeof(title)-1);
    if (!n) { wchar_t wide[NY_UIA_TEXT]; int c = GetWindowTextW(e->hwnd, wide, NY_UIA_TEXT); if (c > 0) WideCharToMultiByte(CP_UTF8, 0, wide, -1, title, sizeof(title), NULL, NULL); }
    int count = MultiByteToWideChar(CP_UTF8, 0, title, -1, NULL, 0);
    if (count > 0) { BSTR b = SysAllocStringLen(NULL, count-1); if (!b) return E_OUTOFMEMORY; MultiByteToWideChar(CP_UTF8, 0, title, -1, b, count); out->vt = VT_BSTR; out->bstrVal = b; }
  } else if (id == UIA_AutomationIdPropertyId && n) {
    int count = MultiByteToWideChar(CP_UTF8, 0, n->id, -1, NULL, 0);
    if (count > 0) { BSTR b = SysAllocStringLen(NULL, count-1); if (!b) return E_OUTOFMEMORY; MultiByteToWideChar(CP_UTF8, 0, n->id, -1, b, count); out->vt = VT_BSTR; out->bstrVal = b; }
  } else if (id == UIA_IsEnabledPropertyId) { out->vt = VT_BOOL; out->boolVal = (!n || !(n->state & NY_UIA_DISABLED)) ? VARIANT_TRUE : VARIANT_FALSE; }
  else if (id == UIA_HasKeyboardFocusPropertyId) { out->vt = VT_BOOL; out->boolVal = n && (n->state & NY_UIA_FOCUSED) ? VARIANT_TRUE : VARIANT_FALSE; }
  else if (id == UIA_IsKeyboardFocusablePropertyId) { out->vt = VT_BOOL; out->boolVal = n && (n->actions & NY_UIA_FOCUS) ? VARIANT_TRUE : VARIANT_FALSE; }
  else if (id == UIA_IsControlElementPropertyId || id == UIA_IsContentElementPropertyId) { out->vt = VT_BOOL; out->boolVal = VARIANT_TRUE; }
  else if (id == UIA_IsOffscreenPropertyId) {
    RECT client = {0};
    BOOL offscreen = !IsWindowVisible(e->hwnd) || IsIconic(e->hwnd) || !GetClientRect(e->hwnd, &client);
    if (!offscreen && n) {
      double left = n->x, top = n->y, right = n->x + n->w, bottom = n->y + n->h;
      offscreen = n->w <= 0 || n->h <= 0 || right <= client.left || bottom <= client.top ||
                  left >= client.right || top >= client.bottom;
    }
    out->vt = VT_BOOL; out->boolVal = offscreen ? VARIANT_TRUE : VARIANT_FALSE;
  }
  else if (id == UIA_ToggleToggleStatePropertyId && n &&
           (!strcmp(n->role, "checkbox") || !strcmp(n->role, "radio") || !strcmp(n->role, "switch"))) {
    out->vt = VT_I4; out->lVal = (n->state & NY_UIA_CHECKED) ? ToggleState_On : ToggleState_Off;
  }
  else if (id == UIA_ValueValuePropertyId && n) {
    int count = MultiByteToWideChar(CP_UTF8, 0, n->value, -1, NULL, 0);
    if (count > 0) { BSTR b = SysAllocStringLen(NULL, count-1); if (!b) return E_OUTOFMEMORY; MultiByteToWideChar(CP_UTF8, 0, n->value, -1, b, count); out->vt = VT_BSTR; out->bstrVal = b; }
  }
  return S_OK;
}
static HRESULT STDMETHODCALLTYPE ny_uia_host(IRawElementProviderSimple *p, IRawElementProviderSimple **out) {
  NyUiaElement *e = ny_uia_from_simple(p);
  if (!out) return E_POINTER;
  *out = NULL;
  return UiaHostProviderFromHwnd(e->hwnd, out);
}

static HRESULT STDMETHODCALLTYPE ny_uia_navigate(IRawElementProviderFragment *p, enum NavigateDirection direction, IRawElementProviderFragment **out) {
  NyUiaElement *e = ny_uia_from_fragment(p); NyUiaWindow *w;
  if (!out) return E_POINTER;
  *out = NULL;
  if (!ny_uia_element_valid(e)) return UIA_E_ELEMENTNOTAVAILABLE;
  w = ny_uia_window(e->hwnd, FALSE);
  int next = -1;
  if (direction == NavigateDirection_Parent) {
    if (e->node >= 0) next = w->nodes[e->node].parent;
    if (next < 0) next = -1;
  } else if (direction == NavigateDirection_FirstChild || direction == NavigateDirection_LastChild) {
    int step = direction == NavigateDirection_FirstChild ? 1 : -1;
    int i = direction == NavigateDirection_FirstChild ? 0 : w->count-1;
    for (; i >= 0 && i < w->count; i += step) if (w->nodes[i].parent == e->node) { next = i; break; }
  } else if (e->node >= 0) {
    next = ny_uia_sibling(w, e->node, direction == NavigateDirection_NextSibling ? 1 : -1);
  }
  if ((direction == NavigateDirection_Parent && e->node < 0) ||
      (next == -1 && direction != NavigateDirection_Parent)) return S_OK;
  NyUiaElement *child = ny_uia_new(e->hwnd, next);
  if (!child) return E_OUTOFMEMORY;
  *out = &child->fragment; return S_OK;
}
static HRESULT STDMETHODCALLTYPE ny_uia_runtime_id(IRawElementProviderFragment *p, SAFEARRAY **out) {
  NyUiaElement *e = ny_uia_from_fragment(p);
  if (!out) return E_POINTER;
  *out = NULL;
  if (!ny_uia_element_valid(e)) return UIA_E_ELEMENTNOTAVAILABLE;
  SAFEARRAY *a = SafeArrayCreateVector(VT_I4, 0, 3); if (!a) return E_OUTOFMEMORY;
  LONG ids[3] = {UiaAppendRuntimeId, (LONG)(ULONG_PTR)e->hwnd, e->node + 1};
  for (LONG i = 0; i < 3; ++i) SafeArrayPutElement(a, &i, &ids[i]);
  *out = a; return S_OK;
}
static HRESULT STDMETHODCALLTYPE ny_uia_rect(IRawElementProviderFragment *p, struct UiaRect *out) {
  NyUiaElement *e = ny_uia_from_fragment(p);
  if (!out) return E_POINTER;
  if (!ny_uia_element_valid(e)) return UIA_E_ELEMENTNOTAVAILABLE;
  ny_uia_bounds(e->hwnd, e->node, out); return S_OK;
}
static HRESULT STDMETHODCALLTYPE ny_uia_embedded(IRawElementProviderFragment *p, SAFEARRAY **out) { (void)p; if (!out) return E_POINTER; *out = NULL; return S_OK; }
static HRESULT STDMETHODCALLTYPE ny_uia_focus(IRawElementProviderFragment *p) {
  NyUiaElement *e = ny_uia_from_fragment(p);
  if (!ny_uia_element_valid(e) || e->node < 0) return UIA_E_ELEMENTNOTAVAILABLE;
  SetForegroundWindow(e->hwnd);
  return ny_uia_queue(e->hwnd, e->node, "focus", "");
}
static HRESULT STDMETHODCALLTYPE ny_uia_fragment_root(IRawElementProviderFragment *p, IRawElementProviderFragmentRoot **out) {
  NyUiaElement *e = ny_uia_from_fragment(p);
  if (!out) return E_POINTER;
  *out = NULL;
  if (!ny_uia_element_valid(e)) return UIA_E_ELEMENTNOTAVAILABLE;
  NyUiaElement *root = ny_uia_new(e->hwnd, -1); if (!root) return E_OUTOFMEMORY;
  *out = &root->fragment_root; return S_OK;
}
static HRESULT STDMETHODCALLTYPE ny_uia_point(IRawElementProviderFragmentRoot *p, double x, double y, IRawElementProviderFragment **out) {
  NyUiaElement *e = ny_uia_from_root(p); NyUiaWindow *w;
  if (!out) return E_POINTER;
  *out = NULL;
  if (!ny_uia_element_valid(e)) return UIA_E_ELEMENTNOTAVAILABLE;
  w = ny_uia_window(e->hwnd, FALSE);
  for (int i = w->count-1; i >= 0; --i) {
    struct UiaRect r; ny_uia_bounds(e->hwnd, i, &r);
    if (x >= r.left && x < r.left+r.width && y >= r.top && y < r.top+r.height) {
      NyUiaElement *hit = ny_uia_new(e->hwnd, i); if (!hit) return E_OUTOFMEMORY;
      *out = &hit->fragment; return S_OK;
    }
  }
  InterlockedIncrement(&e->refs); *out = &e->fragment; return S_OK;
}
static HRESULT STDMETHODCALLTYPE ny_uia_get_focus(IRawElementProviderFragmentRoot *p, IRawElementProviderFragment **out) {
  NyUiaElement *e = ny_uia_from_root(p); NyUiaWindow *w;
  if (!out) return E_POINTER;
  *out = NULL;
  if (!ny_uia_element_valid(e)) return UIA_E_ELEMENTNOTAVAILABLE;
  w = ny_uia_window(e->hwnd, FALSE);
  for (int i = 0; i < w->count; ++i) if (w->nodes[i].state & NY_UIA_FOCUSED) {
    NyUiaElement *focused = ny_uia_new(e->hwnd, i); if (!focused) return E_OUTOFMEMORY;
    *out = &focused->fragment; return S_OK;
  }
  return S_OK;
}
static HRESULT STDMETHODCALLTYPE ny_uia_invoke(IInvokeProvider *p) {
  NyUiaElement *e = ny_uia_from_invoke(p);
  if (!ny_uia_element_valid(e) || e->node < 0) return UIA_E_ELEMENTNOTAVAILABLE;
  return ny_uia_queue(e->hwnd, e->node, "activate", "");
}
static HRESULT STDMETHODCALLTYPE ny_uia_toggle(IToggleProvider *p) {
  NyUiaElement *e = ny_uia_from_toggle(p);
  if (!ny_uia_element_valid(e) || e->node < 0) return UIA_E_ELEMENTNOTAVAILABLE;
  return ny_uia_queue(e->hwnd, e->node, "activate", "");
}
static HRESULT STDMETHODCALLTYPE ny_uia_toggle_state(IToggleProvider *p, enum ToggleState *out) {
  NyUiaElement *e = ny_uia_from_toggle(p);
  if (!out) return E_POINTER;
  if (!ny_uia_element_valid(e) || e->node < 0) return UIA_E_ELEMENTNOTAVAILABLE;
  *out = (ny_uia_window(e->hwnd, FALSE)->nodes[e->node].state & NY_UIA_CHECKED) ? ToggleState_On : ToggleState_Off;
  return S_OK;
}
static HRESULT STDMETHODCALLTYPE ny_uia_value_set(IValueProvider *p, LPCWSTR value) {
  NyUiaElement *e = ny_uia_from_value(p); char utf8[NY_UIA_TEXT] = {0};
  if (!ny_uia_element_valid(e) || e->node < 0) return UIA_E_ELEMENTNOTAVAILABLE;
  if (value) WideCharToMultiByte(CP_UTF8, 0, value, -1, utf8, sizeof(utf8), NULL, NULL);
  return ny_uia_queue(e->hwnd, e->node, "set_value", utf8);
}
static HRESULT STDMETHODCALLTYPE ny_uia_value_get(IValueProvider *p, BSTR *out) {
  NyUiaElement *e = ny_uia_from_value(p);
  if (!out) return E_POINTER;
  *out = NULL;
  if (!ny_uia_element_valid(e) || e->node < 0) return UIA_E_ELEMENTNOTAVAILABLE;
  NyUiaNode *n = &ny_uia_window(e->hwnd, FALSE)->nodes[e->node];
  int count = MultiByteToWideChar(CP_UTF8, 0, n->value, -1, NULL, 0);
  *out = count ? SysAllocStringLen(NULL, count-1) : SysAllocString(L"");
  if (!*out) return E_OUTOFMEMORY;
  if (count) MultiByteToWideChar(CP_UTF8, 0, n->value, -1, *out, count);
  return S_OK;
}
static HRESULT STDMETHODCALLTYPE ny_uia_value_readonly(IValueProvider *p, WINBOOL *out) { (void)p; if (!out) return E_POINTER; *out = FALSE; return S_OK; }
static HRESULT STDMETHODCALLTYPE ny_uia_range_set(IRangeValueProvider *p, double value) {
  NyUiaElement *e = ny_uia_from_range(p); char text[64];
  if (!ny_uia_element_valid(e) || e->node < 0) return UIA_E_ELEMENTNOTAVAILABLE;
  NyUiaNode *n = &ny_uia_window(e->hwnd, FALSE)->nodes[e->node];
  if (!strcmp(n->role, "progressbar")) return UIA_E_INVALIDOPERATION;
  if (value < n->min || value > n->max) return UIA_E_INVALIDOPERATION;
  snprintf(text, sizeof(text), "%.17g", value);
  return ny_uia_queue(e->hwnd, e->node, "set_value", text);
}
static HRESULT STDMETHODCALLTYPE ny_uia_range_get(IRangeValueProvider *p, double *out) {
  NyUiaElement *e = ny_uia_from_range(p); if (!out) return E_POINTER;
  if (!ny_uia_element_valid(e) || e->node < 0) return UIA_E_ELEMENTNOTAVAILABLE;
  *out = atof(ny_uia_window(e->hwnd, FALSE)->nodes[e->node].value); return S_OK;
}
static HRESULT STDMETHODCALLTYPE ny_uia_range_readonly(IRangeValueProvider *p, WINBOOL *out) {
  NyUiaElement *e = ny_uia_from_range(p);
  if (!out) return E_POINTER;
  if (!ny_uia_element_valid(e) || e->node < 0) return UIA_E_ELEMENTNOTAVAILABLE;
  *out = !strcmp(ny_uia_window(e->hwnd, FALSE)->nodes[e->node].role, "progressbar");
  return S_OK;
}
static HRESULT STDMETHODCALLTYPE ny_uia_range_max(IRangeValueProvider *p, double *out) { NyUiaElement *e = ny_uia_from_range(p); if (!out) return E_POINTER; if (!ny_uia_element_valid(e) || e->node < 0) return UIA_E_ELEMENTNOTAVAILABLE; *out = ny_uia_window(e->hwnd, FALSE)->nodes[e->node].max; return S_OK; }
static HRESULT STDMETHODCALLTYPE ny_uia_range_min(IRangeValueProvider *p, double *out) { NyUiaElement *e = ny_uia_from_range(p); if (!out) return E_POINTER; if (!ny_uia_element_valid(e) || e->node < 0) return UIA_E_ELEMENTNOTAVAILABLE; *out = ny_uia_window(e->hwnd, FALSE)->nodes[e->node].min; return S_OK; }
static HRESULT STDMETHODCALLTYPE ny_uia_range_large(IRangeValueProvider *p, double *out) { (void)p; if (!out) return E_POINTER; *out = 0.1; return S_OK; }
static HRESULT STDMETHODCALLTYPE ny_uia_range_small(IRangeValueProvider *p, double *out) { (void)p; if (!out) return E_POINTER; *out = 0.01; return S_OK; }

static LRESULT CALLBACK ny_uia_subclass(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp, UINT_PTR id, DWORD_PTR data) {
  (void)id; (void)data;
  if (msg == WM_GETOBJECT && (LONG)lp == UiaRootObjectId) {
    NyUiaWindow *w = ny_uia_window(hwnd, TRUE);
    if (!w) return 0;
    if (!w->root) {
      NyUiaElement *root = ny_uia_new(hwnd, -1);
      if (!root) return 0;
      w->root = &root->simple;
    }
    return UiaReturnRawElementProvider(hwnd, wp, lp, w->root);
  }
  return DefSubclassProc(hwnd, msg, wp, lp);
}

int nytrix_uia_attach(HWND hwnd) {
  if (!hwnd || !ny_uia_window(hwnd, TRUE)) return 0;
  return SetWindowSubclass(hwnd, ny_uia_subclass, 0x4e595549u, 0) ? 1 : 0;
}
void nytrix_uia_detach(HWND hwnd) {
  NyUiaWindow *w = ny_uia_window(hwnd, FALSE);
  if (!w) return;
  RemoveWindowSubclass(hwnd, ny_uia_subclass, 0x4e595549u);
  if (w->root) w->root->lpVtbl->Release(w->root);
  memset(w, 0, sizeof(*w));
}
void nytrix_uia_clear(HWND hwnd) {
  NyUiaWindow *w = ny_uia_window(hwnd, TRUE);
  if (!w) return;
  if (w->root) { w->root->lpVtbl->Release(w->root); w->root = NULL; }
  ++w->generation; if (!w->generation) ++w->generation;
  w->count = 0; w->action_head = 0; w->action_count = 0;
}
int nytrix_uia_add_node(HWND hwnd, const char *id, const char *parent,
                        const char *role, const char *name, const char *value,
                        double x, double y, double width, double height,
                        double min, double max, unsigned state, unsigned actions) {
  NyUiaWindow *w = ny_uia_window(hwnd, TRUE);
  if (!w || w->count >= NY_UIA_NODES || !id || !*id) return 0;
  NyUiaNode *n = &w->nodes[w->count]; memset(n, 0, sizeof(*n));
  strncpy(n->id, id, sizeof(n->id)-1); strncpy(n->role, role ? role : "group", sizeof(n->role)-1);
  if (name) strncpy(n->name, name, sizeof(n->name)-1);
  if (value) strncpy(n->value, value, sizeof(n->value)-1);
  n->parent = parent && *parent ? ny_uia_find(w, parent) : -1;
  n->x = x; n->y = y; n->w = width; n->h = height; n->min = min; n->max = max;
  n->state = state; n->actions = actions;
  return ++w->count;
}
int nytrix_uia_pop_action(HWND hwnd, char *id, int id_cap, char *action,
                          int action_cap, char *value, int value_cap) {
  NyUiaWindow *w = ny_uia_window(hwnd, FALSE);
  if (!w || !w->action_count) return 0;
  NyUiaAction *a = &w->actions[w->action_head];
  if (id && id_cap > 0) snprintf(id, id_cap, "%s", a->id);
  if (action && action_cap > 0) snprintf(action, action_cap, "%s", a->action);
  if (value && value_cap > 0) snprintf(value, value_cap, "%s", a->value);
  memset(a, 0, sizeof(*a));
  w->action_head = (w->action_head + 1) % NY_UIA_ACTIONS; --w->action_count;
  return 1;
}
HRESULT nytrix_uia_notify(HWND hwnd) {
  NyUiaWindow *w = ny_uia_window(hwnd, FALSE);
  if (!w) return E_INVALIDARG;
  if (!w->root) {
    NyUiaElement *root = ny_uia_new(hwnd, -1);
    if (!root) return E_OUTOFMEMORY;
    w->root = &root->simple;
  }
  HRESULT hr = UiaRaiseStructureChangedEvent(w->root,
      StructureChangeType_ChildrenInvalidated, NULL, 0);
  for (int i = 0; i < w->count; ++i) {
    NyUiaNode *n = &w->nodes[i];
    if (!(n->state & NY_UIA_FOCUSED)) continue;
    if (strcmp(w->last_focus_id, n->id) != 0) {
      NyUiaElement *focus = ny_uia_new(hwnd, i);
      if (focus) {
        HRESULT focus_hr = UiaRaiseAutomationEvent(&focus->simple,
            UIA_AutomationFocusChangedEventId);
        focus->simple.lpVtbl->Release(&focus->simple);
        if (SUCCEEDED(focus_hr))
          strncpy(w->last_focus_id, n->id, sizeof(w->last_focus_id) - 1);
        else if (SUCCEEDED(hr)) hr = focus_hr;
      } else if (SUCCEEDED(hr)) hr = E_OUTOFMEMORY;
    }
    return hr;
  }
  w->last_focus_id[0] = 0;
  return hr;
}

#endif
