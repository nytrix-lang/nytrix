;; Keywords: provider uia win32 platform window ui os
;; Win32 UI Automation provider and window-local semantic tree.
;; References:
;; - core.os.ui.window.platform.win32
module core.os.ui.window.platform.win32.uia_provider(attach, detach, clear, notify, add_node, pop_action, _subclass, _qi_simple, _qi_fragment, _qi_root, _qi_invoke, _qi_toggle, _qi_value, _qi_range, _add_simple, _add_fragment, _add_root, _add_invoke, _add_toggle, _add_value, _add_range, _release_simple, _release_fragment, _release_root, _release_invoke, _release_toggle, _release_value, _release_range, _options, _pattern, _property, _host, _navigate, _runtime_id, _rect, _embedded, _set_focus, _get_root, _from_point, _get_focus, _invoke, _toggle, _toggle_state, _value_set, _value_get, _value_readonly, _range_set, _range_get, _range_readonly, _range_max, _range_min, _range_large, _range_small, _options_fragment, _pattern_fragment, _property_fragment, _host_fragment, _options_root, _pattern_root, _property_root, _host_root, _navigate_root, _runtime_id_root, _rect_root, _embedded_root, _set_focus_root, _get_root_root)
use core
use core.str as str

;; Window state is attached through a Win32 property, so it follows HWND
;; lifetime and does not depend on a process-global window table.
def _NODE_SIZE = 1392
def _ACTION_SIZE = 800
def _NODES = 512
def _ACTIONS = 32
def _ACTIVATE = 1
def _FOCUS = 2
def _SET_VALUE = 4
def _INCREMENT = 8
def _DECREMENT = 16
def _DISABLED = 1
def _FOCUSED = 2
def _CHECKED = 4
def _SELECTED = 8
def _EXPANDED = 16
def _PRESSED = 32
def _PROP = "Nytrix.UIA.Provider"
#windows {
   #link "user32"
   #link "comctl32"
   #link "uiautomationcore"
   #link "oleaut32"
   extern "" {
      fn GetPropA(ptr hwnd, ptr name) ptr
      fn SetPropA(ptr hwnd, ptr name, ptr value) i32
      fn RemovePropA(ptr hwnd, ptr name) ptr
      fn SetWindowSubclass(ptr hwnd, ptr proc, u64 id, u64 data) i32
      fn RemoveWindowSubclass(ptr hwnd, ptr proc, u64 id) i32
      fn DefSubclassProc(ptr hwnd, u32 message, u64 wp, i64 lp) i64
      fn GetClientRect(ptr hwnd, ptr rect) i32
      fn ClientToScreen(ptr hwnd, ptr point) i32
      fn IsWindowVisible(ptr hwnd) i32
      fn IsIconic(ptr hwnd) i32
      fn GetWindowTextW(ptr hwnd, ptr text, i32 capacity) i32
      fn SetForegroundWindow(ptr hwnd) i32
      fn PostMessageW(ptr hwnd, u32 message, u64 wp, i64 lp) i32
      fn UiaReturnRawElementProvider(ptr hwnd, u64 wp, i64 lp, ptr provider) i64
      fn UiaHostProviderFromHwnd(ptr hwnd, ptr out) i32
      fn UiaRaiseStructureChangedEvent(ptr provider, i32 change, ptr runtime_id, i32 count) i32
      fn UiaRaiseAutomationEvent(ptr provider, i32 event_id) i32
      fn SafeArrayCreateVector(u16 vt, i32 lower, u32 count) ptr
      fn SafeArrayPutElement(ptr array, ptr index, ptr value) i32
      fn SysAllocStringLen(ptr source, u32 count) ptr
      fn VariantInit(ptr variant)
      fn MultiByteToWideChar(u32 cp, u32 flags, ptr input, i32 input_size, ptr output, i32 output_size) i32
      fn WideCharToMultiByte(u32 cp, u32 flags, ptr input, i32 input_size, ptr output, i32 output_size, ptr replacement, ptr used_default) i32
   }
}

;; Win32-only helpers: compiled for Windows targets, absent elsewhere.
#windows {
   fn _state(ptr hwnd, bool create) ptr {
      if !hwnd { return 0 }
      def name = cstr(_PROP)
      def state = GetPropA(hwnd, name)
      if state || !create { return state }
      state = zalloc(304)
      if !state { return 0 }
      def nodes = zalloc(_NODE_SIZE * _NODES)
      def actions = zalloc(_ACTION_SIZE * _ACTIONS)
      if !nodes || !actions {
         if nodes { free(nodes) }
         if actions { free(actions) }
         free(state)
         return 0
      }
      store64(state, hwnd, 0)
      store32(state, 1, 8)
      store64(state, nodes, 24)
      store64(state, actions, 32)
      if !SetPropA(hwnd, name, state) {
         free(nodes, actions, state)
         return 0
      }
      state
   }
   fn _subclass_address() ptr {
      def holder=zalloc(8)
      if !holder { return 0 }
      store64(holder,uia_provider._subclass,0)
      def address=load64(holder,0)
      free(holder)
      address
   }
   fn _node(ptr state, int index) ptr {
      if !state || index < 0 || index >= load32(state, 12) { return 0 }
      ptr_add(load64(state, 24), index * _NODE_SIZE)
   }
   fn _node_find(ptr state, ptr id) int {
      if !state || !id { return -1 }
      mut i = 0
      while i < load32(state, 12) {
         def node = _node(state, i)
         if strcmp(node, id) == 0 { return i }
         i += 1
      }
      -1
   }
   fn _copy(ptr dst, int cap, ptr src) any {
      if !dst || cap <= 0 { return }
      __memset(dst, 0, cap)
      if !src { return }
      mut n = 0
      while n + 1 < cap && load8(src, n) != 0 { n += 1 }
      if n > 0 { __memcpy(dst, src, n) }
   }
   fn _cstrlen(ptr s) int {
      if !s { return 0 }
      mut n = 0
      while load8(s,n) != 0 { n += 1 }
      n
   }
   fn _owner(ptr iface, int offset) ptr { ptr_add(iface, -offset) }
   fn _hwnd(ptr e) ptr { load64(e, 64) }
   fn _index(ptr e) int { load32(e, 72) }
   fn _generation(ptr e) u32 { load32(e, 80) }
   fn _valid(ptr e) bool {
      if !e { return false }
      def state = _state(_hwnd(e), false)
      state && load32(state, 8) == _generation(e) && _index(e) < load32(state, 12)
   }
   fn _addref(ptr e) u32 { return __atomic_add64(e, 56, 1) + 1 }
   fn _release(ptr e) u32 {
      def refs = __atomic_sub64(e, 56, 1) - 1
      if refs == 0 {
         mut i = 0
         while i < 7 { free(load64(e, i * 8))
            i += 1 }
         free(e)
      }
      refs
   }
   fn _guid(ptr iid, u64 low, u64 high) bool {
      iid && load64(iid, 0) == low && load64(iid, 8) == high
   }
   ;; Construct one COM element with embedded interface slots and instance-owned
   ;; vtables. Ny functions are stored as raw code pointers for native callbacks.
   fn _new(ptr hwnd, int index) ptr {
      def state = _state(hwnd, false)
      if !state || index >= load32(state, 12) { return 0 }
      def e = zalloc(88)
      if !e { return 0 }
      mut i = 0
      while i < 7 {
         def slots = (i == 0 ? 7 : i == 1 ? 13 : i == 2 ? 15 : i == 3 ? 4 : i == 4 ? 5 : i == 5 ? 6 : 10)
         def table = zalloc(slots * 8)
         if !table { _free_tables(e, i) free(e) return 0 }
         store64(e, table, i * 8)
         i += 1
      }
      _fill_tables(e)
      store64(e, 1, 56)
      store64(e, hwnd, 64)
      store32(e, index, 72)
      store32(e, load32(state, 8), 80)
      e
   }
   fn _free_tables(ptr e, int count) any {
      mut i = 0
      while i < count { free(load64(e, i * 8))
         i += 1 }
   }
   fn _fill_tables(ptr e) any {
      def s = load64(e, 0)
      store64(s, uia_provider._qi_simple, 0)
      store64(s, uia_provider._add_simple, 8)
      store64(s, uia_provider._release_simple, 16)
      store64(s, uia_provider._options, 24)
      store64(s, uia_provider._pattern, 32)
      store64(s, uia_provider._property, 40)
      store64(s, uia_provider._host, 48)
      def f = load64(e, 8)
      store64(f, uia_provider._qi_fragment, 0)
      store64(f, uia_provider._add_fragment, 8)
      store64(f, uia_provider._release_fragment, 16)
      store64(f, uia_provider._options_fragment, 24)
      store64(f, uia_provider._pattern_fragment, 32)
      store64(f, uia_provider._property_fragment, 40)
      store64(f, uia_provider._host_fragment, 48)
      store64(f, uia_provider._navigate, 56)
      store64(f, uia_provider._runtime_id, 64)
      store64(f, uia_provider._rect, 72)
      store64(f, uia_provider._embedded, 80)
      store64(f, uia_provider._set_focus, 88)
      store64(f, uia_provider._get_root, 96)
      def r = load64(e, 16)
      store64(r,uia_provider._qi_root,0)
      store64(r,uia_provider._add_root,8)
      store64(r,uia_provider._release_root,16)
      store64(r, uia_provider._options_root, 24)
      store64(r, uia_provider._pattern_root, 32)
      store64(r, uia_provider._property_root, 40)
      store64(r, uia_provider._host_root, 48)
      store64(r, uia_provider._navigate_root,56)
      store64(r,uia_provider._runtime_id_root,64)
      store64(r,uia_provider._rect_root,72)
      store64(r,uia_provider._embedded_root,80)
      store64(r,uia_provider._set_focus_root,88)
      store64(r,uia_provider._get_root_root,96)
      store64(r, uia_provider._from_point, 104)
      store64(r, uia_provider._get_focus, 112)
      def inv = load64(e, 24)
      store64(inv, uia_provider._qi_invoke, 0)
      store64(inv, uia_provider._add_invoke, 8)
      store64(inv, uia_provider._release_invoke, 16)
      store64(inv, uia_provider._invoke, 24)
      def tog = load64(e, 32)
      store64(tog, uia_provider._qi_toggle, 0)
      store64(tog, uia_provider._add_toggle, 8)
      store64(tog, uia_provider._release_toggle, 16)
      store64(tog, uia_provider._toggle, 24)
      store64(tog, uia_provider._toggle_state, 32)
      def val = load64(e, 40)
      store64(val, uia_provider._qi_value, 0)
      store64(val, uia_provider._add_value, 8)
      store64(val, uia_provider._release_value, 16)
      store64(val, uia_provider._value_set, 24)
      store64(val, uia_provider._value_get, 32)
      store64(val, uia_provider._value_readonly, 40)
      def rng = load64(e, 48)
      store64(rng, uia_provider._qi_range, 0)
      store64(rng, uia_provider._add_range, 8)
      store64(rng, uia_provider._release_range, 16)
      store64(rng, uia_provider._range_set, 24)
      store64(rng, uia_provider._range_get, 32)
      store64(rng, uia_provider._range_readonly, 40)
      store64(rng, uia_provider._range_max, 48)
      store64(rng, uia_provider._range_min, 56)
      store64(rng, uia_provider._range_large, 64)
      store64(rng, uia_provider._range_small, 72)
   }
   fn _iface(ptr e, int index) ptr { ptr_add(e, index * 8) }
   fn _qi(ptr e, ptr iid, ptr out) i32 {
      if !out { return -2147467261 }
      store64(out, 0, 0)
      mut at = -1
      if _guid(iid, 0, 0x46000000000000c0) || _guid(iid, 0x433286fdd6dd68d1, 0x4cd2a2debe9a6686) { at = 0 }
      elif _guid(iid, 0x439c8359f7063da8, 0x877d9a29c5bb9792) { at = 1 }
      elif _index(e) < 0 && _guid(iid, 0x40a9ab8f620ce2a5, 0x589b59753cdecb86) { at = 2 }
      else {
         def node = _node(_state(_hwnd(e), false), _index(e))
         if node {
            def role = ptr_add(node, 256)
            def actions = load32(node, 1388)
            if _guid(iid, 0x47a2e18e54fcb24b, 0xa29975e7cbecd3b4) && (actions & _ACTIVATE) != 0 { at = 3 }
            elif _guid(iid, 0x433cc4f456d00bd0, 0x92087ea5521a36a8) && (actions & _ACTIVATE) != 0 && (strcmp(role, cstr("checkbox")) == 0 || strcmp(role, cstr("radio")) == 0 || strcmp(role, cstr("switch")) == 0) { at = 4 }
            elif _guid(iid, 0x42016fb3c7935180, 0x4af6db3af77d74b1) && strcmp(role, cstr("textbox")) == 0 && (actions & _SET_VALUE) != 0 { at = 5 }
            elif _guid(iid, 0x469133e636dc7aef, 0x333d4b27e72be1af) && (strcmp(role, cstr("progressbar")) == 0 || ((strcmp(role, cstr("slider")) == 0 || strcmp(role, cstr("spinbutton")) == 0) && (actions & _SET_VALUE) != 0)) { at = 6 }
         }
      }
      if at < 0 { return -2147467262 }
      store64(out, _iface(e, at), 0)
      _addref(e)
      0
   }
   fn _qi_simple(ptr p, ptr iid, ptr out) i32 { return _qi(_owner(p, 0), iid, out) }
   fn _qi_fragment(ptr p, ptr iid, ptr out) i32 { return _qi(_owner(p, 8), iid, out) }
   fn _qi_root(ptr p, ptr iid, ptr out) i32 { return _qi(_owner(p, 16), iid, out) }
   fn _qi_invoke(ptr p, ptr iid, ptr out) i32 { return _qi(_owner(p, 24), iid, out) }
   fn _qi_toggle(ptr p, ptr iid, ptr out) i32 { return _qi(_owner(p, 32), iid, out) }
   fn _qi_value(ptr p, ptr iid, ptr out) i32 { return _qi(_owner(p, 40), iid, out) }
   fn _qi_range(ptr p, ptr iid, ptr out) i32 { return _qi(_owner(p, 48), iid, out) }
   fn _add_simple(ptr p) u32 { return _addref(_owner(p, 0)) }
   fn _add_fragment(ptr p) u32 { return _addref(_owner(p, 8)) }
   fn _add_root(ptr p) u32 { return _addref(_owner(p, 16)) }
   fn _add_invoke(ptr p) u32 { return _addref(_owner(p, 24)) }
   fn _add_toggle(ptr p) u32 { return _addref(_owner(p, 32)) }
   fn _add_value(ptr p) u32 { return _addref(_owner(p, 40)) }
   fn _add_range(ptr p) u32 { return _addref(_owner(p, 48)) }
   fn _release_simple(ptr p) u32 { return _release(_owner(p, 0)) }
   fn _release_fragment(ptr p) u32 { return _release(_owner(p, 8)) }
   fn _release_root(ptr p) u32 { return _release(_owner(p, 16)) }
   fn _release_invoke(ptr p) u32 { return _release(_owner(p, 24)) }
   fn _release_toggle(ptr p) u32 { return _release(_owner(p, 32)) }
   fn _release_value(ptr p) u32 { return _release(_owner(p, 40)) }
   fn _release_range(ptr p) u32 { return _release(_owner(p, 48)) }
   fn _options(ptr self, ptr out) i32 { if !out { return -2147467261 } store32(out, 2, 0) return 0 }
   fn _pattern(ptr p, i32 id, ptr out) i32 {
      if !out { return -2147467261 }
      store64(out, 0, 0)
      def e = _owner(p, 0)
      if !_valid(e) || _index(e) < 0 { return 0 }
      def node = _node(_state(_hwnd(e), false), _index(e))
      def role = ptr_add(node, 256)
      def actions = load32(node, 1388)
      mut at = -1
      if id == 10000 && (actions & _ACTIVATE) != 0 { at = 3 }
      elif id == 10015 && (actions & _ACTIVATE) != 0 && (strcmp(role,cstr("checkbox")) == 0 || strcmp(role,cstr("radio")) == 0 || strcmp(role,cstr("switch")) == 0) { at = 4 }
      elif id == 10002 && strcmp(role,cstr("textbox")) == 0 && (actions & _SET_VALUE) != 0 { at = 5 }
      elif id == 10003 && (strcmp(role,cstr("progressbar")) == 0 || ((strcmp(role,cstr("slider")) == 0 || strcmp(role,cstr("spinbutton")) == 0) && (actions & _SET_VALUE) != 0)) { at = 6 }
      if at >= 0 { store64(out, _iface(e, at), 0) _addref(e) }
      0
   }
   fn _bstr(ptr text) ptr {
      if !text { return SysAllocStringLen(0, 0) }
      def count = MultiByteToWideChar(65001, 0, text, -1, 0, 0)
      if count <= 0 { return 0 }
      def b = SysAllocStringLen(0, count - 1)
      if !b { return 0 }
      MultiByteToWideChar(65001, 0, text, -1, b, count)
      b
   }
   fn _property(ptr p, i32 id, ptr out) i32 {
      def e = _owner(p, 0)
      if !out { return -2147467261 }
      VariantInit(out)
      if !_valid(e) { return -2147220991 }
      def node = _index(e) >= 0 ? _node(_state(_hwnd(e), false), _index(e)) : 0
      mut text = 0
      mut owned_title = 0
      if id == 30003 {
         store16(out,3,0)
         store32(out,node ? _role_id(ptr_add(node,256)) : 50032,8)
      }
      elif id == 30005 || id == 30011 || id == 30045 {
         if id == 30005 {
            if node { text=ptr_add(node,304) }
            else { owned_title=_window_title(_hwnd(e)) text=owned_title }
         }
         elif id == 30011 { text=node ? ptr_add(node,0) : 0 }
         else { text=node ? ptr_add(node,816) : 0 }
         if text {
            def b=_bstr(text)
            if owned_title { free(owned_title) }
            if !b { return -2147024882 }
            store16(out,8,0)
            store64(out,b,8)
         }
      }
      elif id == 30010 { store16(out,11,0) store16(out,(!node || (load32(node,1384)&_DISABLED)==0) ? -1 : 0,8) }
      elif id == 30008 { store16(out,11,0) store16(out,node && (load32(node,1384)&_FOCUSED)!=0 ? -1 : 0,8) }
      elif id == 30009 { store16(out,11,0) store16(out,node && (load32(node,1388)&_FOCUS)!=0 ? -1 : 0,8) }
      elif id == 30016 || id == 30017 { store16(out,11,0) store16(out,-1,8) }
      elif id == 30022 {
         def client=zalloc(16)
         mut offscreen=!IsWindowVisible(_hwnd(e)) || IsIconic(_hwnd(e)) || !client
         if client && !offscreen {
            if !GetClientRect(_hwnd(e),client) { offscreen=true }
            elif node {
               def left=load64_f64(node,1336)
               def top=load64_f64(node,1344)
               def right=left+load64_f64(node,1352)
               def bottom=top+load64_f64(node,1360)
               offscreen=load64_f64(node,1352)<=0 || load64_f64(node,1360)<=0 || right<=load32(client,0) || bottom<=load32(client,4) || left>=load32(client,8) || top>=load32(client,12)
            }
         }
         store16(out,11,0)
         store16(out,offscreen ? -1 : 0,8)
         if client { free(client) }
      }
      elif id == 30086 && node && (strcmp(ptr_add(node,256),cstr("checkbox"))==0 || strcmp(ptr_add(node,256),cstr("radio"))==0 || strcmp(ptr_add(node,256),cstr("switch"))==0) {
         store16(out,3,0)
         store32(out,(load32(node,1384)&_CHECKED)!=0 ? 1 : 0,8)
      }
      0
   }
   fn _window_title(ptr hwnd) ptr {
      def wide = zalloc(1024)
      def utf8 = zalloc(2048)
      if !wide || !utf8 { free(wide,utf8) return 0 }
      def n = GetWindowTextW(hwnd, wide, 512)
      if n > 0 { WideCharToMultiByte(65001,0,wide,-1,utf8,2048,0,0) }
      free(wide)
      utf8
   }
   fn _role_id(ptr role) int {
      if strcmp(role,cstr("button"))==0 { return 50000 }
      if strcmp(role,cstr("checkbox"))==0 || strcmp(role,cstr("switch"))==0 { return 50002 }
      if strcmp(role,cstr("radio"))==0 { return 50013 }
      if strcmp(role,cstr("slider"))==0 { return 50015 }
      if strcmp(role,cstr("spinbutton"))==0 { return 50016 }
      if strcmp(role,cstr("textbox"))==0 { return 50004 }
      if strcmp(role,cstr("combobox"))==0 { return 50003 }
      if strcmp(role,cstr("menuitem"))==0 { return 50011 }
      if strcmp(role,cstr("progressbar"))==0 { return 50012 }
      if strcmp(role,cstr("tab"))==0 { return 50019 }
      if strcmp(role,cstr("treeitem"))==0 { return 50024 }
      if strcmp(role,cstr("option"))==0 { return 50008 }
      if strcmp(role,cstr("window"))==0 { return 50032 }
      if strcmp(role,cstr("application"))==0 { return 50025 }
      50026
   }
   fn _host(ptr p, ptr out) i32 { if !out { return -2147467261 } return UiaHostProviderFromHwnd(_hwnd(_owner(p,0)),out) }
   fn _options_fragment(ptr p, ptr out) i32 { return _options(ptr_add(p,-8),out) }
   fn _pattern_fragment(ptr p, i32 id, ptr out) i32 { return _pattern(ptr_add(p,-8),id,out) }
   fn _property_fragment(ptr p, i32 id, ptr out) i32 { return _property(ptr_add(p,-8),id,out) }
   fn _host_fragment(ptr p, ptr out) i32 { return _host(ptr_add(p,-8),out) }
   fn _options_root(ptr p, ptr out) i32 { return _options(ptr_add(p,-16),out) }
   fn _pattern_root(ptr p, i32 id, ptr out) i32 { return _pattern(ptr_add(p,-16),id,out) }
   fn _property_root(ptr p, i32 id, ptr out) i32 { return _property(ptr_add(p,-16),id,out) }
   fn _host_root(ptr p, ptr out) i32 { return _host(ptr_add(p,-16),out) }
   fn _navigate_root(ptr p, i32 d, ptr out) i32 { return _navigate(ptr_add(p,-8),d,out) }
   fn _runtime_id_root(ptr p, ptr out) i32 { return _runtime_id(ptr_add(p,-8),out) }
   fn _rect_root(ptr p, ptr out) i32 { return _rect(ptr_add(p,-8),out) }
   fn _embedded_root(ptr p, ptr out) i32 { return _embedded(ptr_add(p,-8),out) }
   fn _set_focus_root(ptr p) i32 { return _set_focus(ptr_add(p,-8)) }
   fn _get_root_root(ptr p, ptr out) i32 { return _get_root(ptr_add(p,-8),out) }
   fn _navigate(ptr p, i32 direction, ptr out) i32 {
      def e = _owner(p,8)
      if !out { return -2147467261 }
      store64(out,0,0)
      if !_valid(e) { return -2147220991 }
      def state = _state(_hwnd(e),false)
      def index = _index(e)
      mut next = -1
      if direction == 0 && index >= 0 { next = load32(_node(state,index),1328) }
      elif direction == 1 || direction == 2 {
         mut i = direction == 1 ? 0 : load32(state,12)-1
         def step = direction == 1 ? 1 : -1
         while i >= 0 && i < load32(state,12) { if load32(_node(state,i),1328) == index { next=i break } i += step }
      }
      elif index >= 0 {
         def parent = load32(_node(state,index),1328)
         mut i = index + (direction == 3 ? 1 : -1)
         while i >= 0 && i < load32(state,12) { if load32(_node(state,i),1328)==parent { next=i break } i += direction == 3 ? 1 : -1 }
      }
      if next < 0 && direction != 0 { return 0 }
      if next < 0 && direction == 0 && index < 0 { return 0 }
      def child = _new(_hwnd(e),next)
      if !child { return -2147024882 }
      store64(out,ptr_add(child,8),0)
      0
   }
   fn _runtime_id(ptr p, ptr out) i32 {
      def e = _owner(p,8)
      if !out { return -2147467261 }
      store64(out,0,0)
      if !_valid(e) { return -2147220991 }
      def a = SafeArrayCreateVector(3,0,3)
      if !a { return -2147024882 }
      def index_ptr=zalloc(4)
      def value_ptr=zalloc(4)
      if !index_ptr || !value_ptr { free(index_ptr,value_ptr) return -2147024882 }
      mut i=0
      while i<3 { def v = i==0 ? 3 : i==1 ? int(_hwnd(e)) : _index(e)+1 store32(index_ptr,i,0)
         store32(value_ptr,v,0)
         SafeArrayPutElement(a,index_ptr,value_ptr)
         i+=1 }
      free(index_ptr,value_ptr)
      store64(out,a,0)
      0
   }
   fn _rect(ptr p, ptr out) i32 {
      def e = _owner(p,8)
      if !out { return -2147467261 }
      if !_valid(e) { return -2147220991 }
      def state = _state(_hwnd(e),false)
      def node = _index(e)>=0 ? _node(state,_index(e)) : 0
      def client = zalloc(16)
      def point = zalloc(8)
      if !client || !point { free(client,point) return -2147024882 }
      if node { store32(point,int(load64_f64(node,1336)),0)
         store32(point,int(load64_f64(node,1344)),4) }
      if !GetClientRect(_hwnd(e),client) { free(client,point) return -2147467259 }
      ClientToScreen(_hwnd(e),point)
      store64_f64(out,float(load32(point,0)),0)
      store64_f64(out,float(load32(point,4)),8)
      if node { store64_f64(out,load64_f64(node,1352),16)
         store64_f64(out,load64_f64(node,1360),24) }
      else { store64_f64(out,float(load32(client,8)-load32(client,0)),16)
         store64_f64(out,float(load32(client,12)-load32(client,4)),24) }
      free(client,point)
      0
   }
   fn _embedded(ptr p, ptr out) i32 { if !out { return -2147467261 } store64(out,0,0) 0 }
   fn _set_focus(ptr p) i32 { def e=_owner(p,8) if !_valid(e)||_index(e)<0 { return -2147220991 } SetForegroundWindow(_hwnd(e))
      _queue(e,"focus","") }
   fn _get_root(ptr p, ptr out) i32 { def e=_owner(p,8) if !out { return -2147467261 } store64(out,0,0) if !_valid(e) { return -2147220991 } def r=_new(_hwnd(e),-1) if !r { return -2147024882 } store64(out,ptr_add(r,16),0) 0 }
   fn _from_point(ptr p, f64 x, f64 y, ptr out) i32 {
      def e=_owner(p,16)
      if !out { return -2147467261 }
      store64(out,0,0)
      if !_valid(e) { return -2147220991 }
      def state=_state(_hwnd(e),false)
      def bounds=zalloc(32)
      if !bounds { return -2147024882 }
      mut i=load32(state,12)-1
      while i>=0 {
         def hit=_new(_hwnd(e),i)
         if !hit { free(bounds) return -2147024882 }
         _rect(ptr_add(hit,8),bounds)
         def left=load64_f64(bounds,0)
         def top=load64_f64(bounds,8)
         def width=load64_f64(bounds,16)
         def height=load64_f64(bounds,24)
         if x>=left && y>=top && x<left+width && y<top+height {
            store64(out,ptr_add(hit,8),0)
            free(bounds)
            return 0
         }
         _release(hit)
         i-=1
      }
      free(bounds)
      _addref(e)
      store64(out,ptr_add(e,8),0)
      0
   }
   fn _get_focus(ptr p, ptr out) i32 { def e=_owner(p,16) if !out { return -2147467261 } store64(out,0,0) if !_valid(e) { return -2147220991 } def state=_state(_hwnd(e),false) mut i=0 while i<load32(state,12) { if (load32(_node(state,i),1384)&_FOCUSED)!=0 { def hit=_new(_hwnd(e),i) if !hit { return -2147024882 } store64(out,ptr_add(hit,8),0) return 0 } i+=1 } 0 }
   fn _queue(ptr e, str action, str value) i32 {
      def state=_state(_hwnd(e),false)
      def index=_index(e)
      if !state || index<0 || index>=load32(state,12) { return -2147220991 }
      def node=_node(state,index)
      def bit=action=="activate" ? _ACTIVATE : action=="focus" ? _FOCUS : action=="set_value" ? _SET_VALUE : action=="increment" ? _INCREMENT : action=="decrement" ? _DECREMENT : 0
      if bit==0 || (load32(node,1388)&bit)==0 || (load32(node,1384)&_DISABLED)!=0 { return -2147220992 }
      def count=load32(state,20)
      if count>=_ACTIONS { return -2147024882 }
      def at=(load32(state,16)+count)%_ACTIONS
      def a=ptr_add(load64(state,32),at*_ACTION_SIZE)
      __memcpy(a,node,256)
      def action_text = cstr(action)
      def value_text = cstr(value)
      __memcpy(ptr_add(a,256),action_text,_cstrlen(action_text)+1)
      __memcpy(ptr_add(a,288),value_text,min(_cstrlen(value_text),511)+1)
      store32(state,count+1,20)
      PostMessageW(_hwnd(e),0,0,0)
      0
   }
   fn _invoke(ptr p) i32 { def e=_owner(p,24) if !_valid(e) { return -2147220991 } _queue(e,"activate","") }
   fn _toggle(ptr p) i32 { return _invoke(ptr_add(p,-8)) }
   fn _toggle_state(ptr p, ptr out) i32 { def e=_owner(p,32) if !out { return -2147467261 } if !_valid(e)||_index(e)<0 { return -2147220991 } store32(out,(load32(_node(_state(_hwnd(e),false),_index(e)),1384)&_CHECKED)!=0 ? 1 : 0,0) 0 }
   fn _value_set(ptr p, ptr value) i32 { def e=_owner(p,40) if !_valid(e) { return -2147220991 } if !value { return _queue(e,"set_value","") } def count=WideCharToMultiByte(65001,0,value,-1,0,0,0,0) if count<=0 { return -2147024809 } def utf=zalloc(count) if !utf { return -2147024882 } WideCharToMultiByte(65001,0,value,-1,utf,count,0,0) def hr=_queue(e,"set_value",__cstr_to_str(utf)) free(utf) hr }
   fn _value_get(ptr p, ptr out) i32 { def e=_owner(p,40) if !out { return -2147467261 } store64(out,0,0) if !_valid(e)||_index(e)<0 { return -2147220991 } def b=_bstr(ptr_add(_node(_state(_hwnd(e),false),_index(e)),816)) if !b { return -2147024882 } store64(out,b,0) 0 }
   fn _value_readonly(ptr p, ptr out) i32 { if !out { return -2147467261 } store32(out,0,0) 0 }
   fn _range_set(ptr p, f64 value) i32 { def e=_owner(p,48) if !_valid(e)||_index(e)<0 { return -2147220991 } def n=_node(_state(_hwnd(e),false),_index(e)) if strcmp(ptr_add(n,256),cstr("progressbar"))==0 || value<load64_f64(n,1368)||value>load64_f64(n,1376) { return -2146233079 } _queue(e,"set_value",to_str(value)) }
   fn _range_get(ptr p, ptr out) i32 { def e=_owner(p,48) if !out { return -2147467261 } if !_valid(e)||_index(e)<0 { return -2147220991 } def n=_node(_state(_hwnd(e),false),_index(e)) store64_f64(out,str.atof(__cstr_to_str(ptr_add(n,816))),0) 0 }
   fn _range_readonly(ptr p, ptr out) i32 { def e=_owner(p,48) if !out { return -2147467261 } if !_valid(e)||_index(e)<0 { return -2147220991 } store32(out,strcmp(ptr_add(_node(_state(_hwnd(e),false),_index(e)),256),cstr("progressbar"))==0 ? 1 : 0,0) 0 }
   fn _range_max(ptr p, ptr out) i32 { def e=_owner(p,48) if !out { return -2147467261 } if !_valid(e)||_index(e)<0 { return -2147220991 } store64_f64(out,load64_f64(_node(_state(_hwnd(e),false),_index(e)),1376),0) 0 }
   fn _range_min(ptr p, ptr out) i32 { def e=_owner(p,48) if !out { return -2147467261 } if !_valid(e)||_index(e)<0 { return -2147220991 } store64_f64(out,load64_f64(_node(_state(_hwnd(e),false),_index(e)),1368),0) 0 }
   fn _range_large(ptr p, ptr out) i32 { if !out { return -2147467261 } store64_f64(out,0.1,0) 0 }
   fn _range_small(ptr p, ptr out) i32 { if !out { return -2147467261 } store64_f64(out,0.01,0) 0 }
}

fn attach(ptr hwnd) i32 {
   #windows {
      def state=_state(hwnd,true)
      if !state { return 0 }
      if !SetWindowSubclass(hwnd,_subclass_address(),0x4e595549,0) { return 0 }
      return 1
   }
   #else { return 0 }
   #endif
}

fn detach(ptr hwnd) any {
   #windows {
      def state=_state(hwnd,false)
      if !state { return }
      RemoveWindowSubclass(hwnd,_subclass_address(),0x4e595549)
      def root=load64(state,40)
      if root { _release(_owner(root,0)) }
      RemovePropA(hwnd,cstr(_PROP))
      free(load64(state,24),load64(state,32),state)
   }
}

fn clear(ptr hwnd) any {
   #windows {
      def s=_state(hwnd,false)
      if !s { return }
      def root=load64(s,40)
      if root {
         _release(_owner(root,0))
         store64(s,0,40)
      }
      store32(s,load32(s,8)+1,8)
      store32(s,0,12)
      store32(s,0,16)
      store32(s,0,20)
      __memset(ptr_add(s,48),0,256)
   }
   #else { return 0 }
   #endif
}

fn add_node(ptr hwnd, ptr id, ptr parent, ptr role, ptr name, ptr value, f64 x, f64 y, f64 w, f64 h, f64 minv, f64 maxv, u32 state_bits, u32 action_bits) int {
   #windows {
      def s=_state(hwnd,true)
      if !s || !id || load32(s,12)>=_NODES { return 0 }
      def i=load32(s,12)
      def n=ptr_add(load64(s,24),i*_NODE_SIZE)
      _copy(n,256,id)
      _copy(ptr_add(n,256),48,role)
      _copy(ptr_add(n,304),512,name)
      _copy(ptr_add(n,816),512,value)
      store32(n,parent && load8(parent,0)!=0 ? _node_find(s,parent) : -1,1328)
      store64_f64(n,x,1336)
      store64_f64(n,y,1344)
      store64_f64(n,w,1352)
      store64_f64(n,h,1360)
      store64_f64(n,minv,1368)
      store64_f64(n,maxv,1376)
      store32(n,state_bits,1384)
      store32(n,action_bits,1388)
      store32(s,i+1,12)
      i+1
   }
   #else { return 0 }
   #endif
}

fn pop_action(ptr hwnd, ptr id, int id_cap, ptr action, int action_cap, ptr value, int value_cap) int {
   #windows {
      def s=_state(hwnd,false)
      if !s || load32(s,20)==0 { return 0 }
      def a=ptr_add(load64(s,32),load32(s,16)*_ACTION_SIZE)
      _copy(id,id_cap,a)
      _copy(action,action_cap,ptr_add(a,256))
      _copy(value,value_cap,ptr_add(a,288))
      __memset(a,0,_ACTION_SIZE)
      store32(s,(load32(s,16)+1)%_ACTIONS,16)
      store32(s,load32(s,20)-1,20)
      1
   }
   #else { return 0 }
   #endif
}

fn notify(ptr hwnd) i32 {
   #windows {
      def s=_state(hwnd,false)
      if !s { return -2147024809 }
      mut root=load64(s,40)
      if !root {
         def e=_new(hwnd,-1)
         if !e { return -2147024882 }
         root=ptr_add(e,0)
         store64(s,root,40)
      }
      mut hr=UiaRaiseStructureChangedEvent(root,2,0,0)
      mut i=0
      mut focused=false
      while i<load32(s,12) {
         def node=_node(s,i)
         if (load32(node,1384)&_FOCUSED)!=0 {
            focused=true
            def last=ptr_add(s,48)
            if strcmp(last,node)!=0 {
               def e=_new(hwnd,i)
               if !e { if hr>=0 { hr=-2147024882 } }
               else {
                  def event_hr=UiaRaiseAutomationEvent(ptr_add(e,0),20005)
                  if event_hr>=0 { _copy(last,256,node) }
                  elif hr>=0 { hr=event_hr }
                  _release(e)
               }
            }
            break
         }
         i+=1
      }
      if !focused { __memset(ptr_add(s,48),0,256) }
      hr
   }
   #else { return 0 }
   #endif
}

#windows {
   fn _subclass(ptr hwnd, u32 message, u64 wp, i64 lp, u64 id, u64 data) i64 {
      if message==0x003d && lp == -25 {
         def s=_state(hwnd,true)
         if !s { return 0 }
         mut root=load64(s,40)
         if !root {
            def e=_new(hwnd,-1)
            if !e { return 0 }
            root=ptr_add(e,0)
            store64(s,root,40)
         }
         return UiaReturnRawElementProvider(hwnd,wp,lp,root)
      }
      DefSubclassProc(hwnd,message,wp,lp)
   }
}
