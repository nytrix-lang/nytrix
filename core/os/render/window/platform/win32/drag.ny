;; Keywords: drag file ole win32 platform window ui os
;; Helpers for constructing the CF_HDROP payload used by Win32 OLE file drag.
;; References:
;; - core.os.render.window.platform.win32
module core.os.render.window.platform.win32.drag(uri_path, make_hdrop, start_file_drag, _data_qi, _data_addref, _data_release, _data_get, _data_get_here, _data_query, _data_canonical, _data_set, _data_enum, _data_advise, _data_unadvise, _data_enum_advise, _source_qi, _source_addref, _source_release, _source_continue, _source_feedback, _fmt_qi, _fmt_addref, _fmt_release, _fmt_next, _fmt_skip, _fmt_reset, _fmt_clone)
use core
use core.str as str

#windows {
   #link "kernel32"
   #link "ole32"
   extern "" {
      fn GlobalAlloc(u32 flags, u64 bytes) ptr
      fn GlobalLock(ptr memory) ptr
      fn GlobalUnlock(ptr memory) i32
      fn GlobalFree(ptr memory) ptr
      fn GlobalSize(ptr memory) u64
      fn OleInitialize(ptr reserved) i32
      fn OleUninitialize()
      fn DoDragDrop(ptr data, ptr source, u32 allowed, ptr effect) i32
      fn MultiByteToWideChar(u32 codepage, u32 flags, ptr input, i32 input_size, ptr output, i32 output_size) i32
   }
}

fn _ascii_lower(int c) int {
   if c >= 65 && c <= 90 { return c + 32 }
   c
}

;; The result is an owned NUL-terminated UTF-8 path, or null on invalid input.
fn uri_path(any line) ptr {
   if !line { return 0 }
   mut n = 0
   while n<131072 && load8(line, n) != 0 { n += 1 }
   if n==0 || n>=131072 { return 0 }
   mut file_scheme = n >= 7
   if file_scheme {
      def scheme = "file://"
      mut j = 0
      while j < 7 {
         if _ascii_lower(load8(line, j)) != load8(scheme, j) { file_scheme = false }
         j += 1
      }
   }
   mut j = 0
   while j + 2 < n {
      if load8(line, j) == 58 && load8(line, j + 1) == 47 && load8(line, j + 2) == 47 && !file_scheme { return 0 }
      j += 1
   }
   def out = malloc(n + 3)
   if !out { return 0 }
   mut pos = 0
   mut used = 0
   if file_scheme {
      def host = 7
      mut slash = host
      while slash < n && load8(line, slash) != 47 { slash += 1 }
      if slash == n && slash != host { free(out) return 0 }
      if slash > host {
         mut localhost = slash - host == 9
         def local = "localhost"
         j = 0
         while localhost && j < 9 {
            if _ascii_lower(load8(line, host + j)) != load8(local, j) { localhost = false }
            j += 1
         }
         if !localhost {
            store8(out, 92, used) used += 1
            store8(out, 92, used) used += 1
            j = host
            while j < slash {
               def int c=load8(line,j)
               if !((c>=48 && c<=57) || (_ascii_lower(c)>=97 && _ascii_lower(c)<=122) || c==45 || c==46 || c==95) { free(out) return 0 }
               store8(out,c,used) used+=1 j+=1
            }
            store8(out, 92, used) used += 1
         }
         pos = slash + 1
      } else {
         pos = host
         if pos < n && load8(line, pos) == 47 { pos += 1 }
      }
   }
   while pos < n {
      mut int c = load8(line,pos)
      pos+=1
      if file_scheme {
         if c==35 || c==63 { free(out) return 0 }
         if c==37 {
            if pos+1>=n { free(out) return 0 }
            def int hi=str.hex_digit(load8(line,pos))
            def int lo=str.hex_digit(load8(line,pos+1))
            if hi<0 || lo<0 { free(out) return 0 }
            c=16*hi+lo
            pos+=2
         }
      }
      if c == 0 || c<32 { free(out) return 0 }
      if c == 47 { c = 92 }
      store8(out, c, used)
      used += 1
   }
   ;; Accept only drive-absolute or UNC share paths. Raw Windows paths keep
   ;; percent signs literally; only URI paths undergo percent decoding.
   def int drive=used>0 ? _ascii_lower(load8(out,0)) : 0
   def bool local=used>=3 && drive>=97 && drive<=122 && load8(out,1)==58 && load8(out,2)==92
   mut bool unc=false
   if used>=5 && load8(out,0)==92 && load8(out,1)==92 {
      mut int split=2
      while split<used && load8(out,split)!=92 { split+=1 }
      unc=split>2 && split+1<used && load8(out,split+1)!=92 && load8(out,2)!=63 && load8(out,2)!=46
   }
   if !local && !unc { free(out) return 0 }
   store8(out, 0, used)
   out
}

;; Temporary linked entries: next pointer, UTF-16 buffer pointer, byte count.
fn _free_paths(ptr head) any {
   mut ptr node = head
   while node {
      def ptr next = load64(node, 0)
      free(load64(node, 8))
      free(node)
      node = next
   }
}

fn make_hdrop(ptr uri_list) ptr {
   #windows {
      if !uri_list { return 0 }
      mut ptr head = 0
      mut ptr tail = 0
      mut offset = 0
      mut total = 22
      mut valid = true
      while offset<1048576 && load8(uri_list, offset) != 0 {
         while load8(uri_list, offset) == 10 || load8(uri_list, offset) == 13 { offset += 1 }
         if load8(uri_list, offset) == 0 { break }
         def start = offset
         while offset<1048576 && load8(uri_list, offset) != 0 && load8(uri_list, offset) != 10 && load8(uri_list, offset) != 13 { offset += 1 }
         if offset>=1048576 { valid=false break }
         def length = offset - start
         if length == 0 || load8(uri_list, start) == 35 { continue }
         def line = malloc(length + 1)
         if !line { valid = false break }
         __memcpy(line, ptr_add(uri_list, start), length)
         store8(line, 0, length)
         def path = uri_path(line)
         free(line)
         if !path { valid = false break }
         def count = MultiByteToWideChar(65001, 8, path, -1, 0, 0)
         if count == 0 { free(path) valid = false break }
         def wide = malloc(count * 2)
         if !wide { free(path) valid = false break }
         def converted = MultiByteToWideChar(65001, 8, path, -1, wide, count)
         free(path)
         if converted == 0 { free(wide) valid = false break }
         def ptr node = zalloc(24)
         if !node { free(wide) valid = false break }
         store64(node, wide, 8)
         store64(node, count * 2, 16)
         if tail { store64(tail, node, 0) } else { head = node }
         tail = node
         total += count * 2
      }
      if !valid || !head || offset>=1048576 { _free_paths(head) return 0 }
      def mem = GlobalAlloc(0x42, total)
      if !mem { _free_paths(head) return 0 }
      def drop = GlobalLock(mem)
      if !drop { GlobalFree(mem) _free_paths(head) return 0 }
      store32(drop, 20, 0)
      store32(drop, 1, 16)
      mut dest = 20
      mut ptr node = head
      while node {
         def size = load64(node, 16)
         __memcpy(ptr_add(drop, dest), load64(node, 8), size)
         dest += size
         node = load64(node, 0)
      }
      GlobalUnlock(mem)
      _free_paths(head)
      return mem
   }
   #else { return 0 }
   #endif
}

#windows {
   ;; COM objects are allocated with a private vtable. Each uses a 64-bit atomic
   ;; reference count at offset 8 and an object-specific field at offset 16.
   fn _addref(ptr self) u32 { return __atomic_add64(self, 8, 1) + 1 }
   fn _release(ptr self) u32 {
      def count = __atomic_sub64(self, 8, 1) - 1
      if count == 0 {
         free(load64(self, 0))
         free(self)
      }
      return count
   }
   ;; The standard COM interface identifiers used here share the same tail.
   fn _iid_is(ptr iid, int first) bool {
      if !iid || load32(iid, 0) != first || load32(iid, 4) != 0 { return false }
      if load8(iid, 8) != 0xc0 || load8(iid, 15) != 0x46 { return false }
      mut i = 9
      while i < 15 {
         if load8(iid, i) != 0 { return false }
         i += 1
      }
      true
   }
   fn _query(ptr self, ptr iid, ptr out, int kind) i32 {
      if !out { return -2147467261 }
      store64(out, 0, 0)
      if _iid_is(iid, 0) || _iid_is(iid, kind) {
         store64(out, self, 0)
         _addref(self)
         return 0
      }
      return -2147467262
   }
   fn _fmt_qi(ptr self, ptr iid, ptr out) i32 { return _query(self, iid, out, 0x103) }
   fn _fmt_addref(ptr self) u32 { return _addref(self) }
   fn _fmt_release(ptr self) u32 { return _release(self) }
   fn _fmt_next(ptr self, u32 count, ptr out, ptr fetched) i32 {
      if !out || (count != 1 && !fetched) { return -2147467261 }
      mut n = 0
      if count > 0 && load32(self, 16) == 0 {
         store16(out, 15, 0) ;; CF_HDROP
         store64(out, 0, 8) ;; ptd
         store32(out, 1, 16) ;; DVASPECT_CONTENT
         store32(out, -1, 20)
         store32(out, 1, 24) ;; TYMED_HGLOBAL
         store32(self, 1, 16)
         n = 1
      }
      if fetched { store32(fetched, n, 0) }
      return n == count ? 0 : 1
   }
   fn _fmt_skip(ptr self, u32 count) i32 {
      def remaining=1-load32(self,16)
      def next = load32(self, 16) + count
      store32(self, next > 1 ? 1 : next, 16)
      return count<=remaining ? 0 : 1
   }
   fn _fmt_reset(ptr self) i32 { store32(self, 0, 16) return 0 }
   fn _new_format() ptr {
      def self = zalloc(24)
      if !self { return 0 }
      def table = zalloc(7 * 8)
      if !table { free(self) return 0 }
      store64(table, ole_file_drag._fmt_qi, 0)
      store64(table, ole_file_drag._fmt_addref, 8)
      store64(table, ole_file_drag._fmt_release, 16)
      store64(table, ole_file_drag._fmt_next, 24)
      store64(table, ole_file_drag._fmt_skip, 32)
      store64(table, ole_file_drag._fmt_reset, 40)
      store64(table, ole_file_drag._fmt_clone, 48)
      store64(self, table, 0)
      store64(self, 1, 8)
      return self
   }
   fn _fmt_clone(ptr self, ptr out) i32 {
      if !out { return -2147467261 }
      def copy = _new_format()
      if !copy { return -2147024882 }
      store32(copy, load32(self, 16), 16)
      store64(out, copy, 0)
      return 0
   }
   fn _data_qi(ptr self, ptr iid, ptr out) i32 { return _query(self, iid, out, 0x10e) }
   fn _data_addref(ptr self) u32 { return _addref(self) }
   fn _data_release(ptr self) u32 {
      def count = __atomic_sub64(self, 8, 1) - 1
      if count == 0 {
         def files = load64(self, 16)
         if files { GlobalFree(files) }
         free(load64(self, 0))
         free(self)
      }
      return count
   }
   fn _data_query(ptr self, ptr format) i32 {
      if !format { return -2147467261 }
      def index = load32(format, 20)
      if load16(format, 0) == 15 && load32(format, 16) == 1 &&
      (load32(format, 24) & 1) != 0 && (index == -1 || index == 0 || index == 0xffffffff) { return 0 }
      return -2147221404
   }
   fn _data_get(ptr self, ptr format, ptr out) i32 {
      def result = _data_query(self, format)
      if result != 0 { return result }
      if !out { return -2147467261 }
      def files = load64(self, 16)
      def size = GlobalSize(files)
      def copy = GlobalAlloc(2, size)
      if !copy { return -2147024882 }
      def src = GlobalLock(files)
      def dst = GlobalLock(copy)
      if !src || !dst {
         if src { GlobalUnlock(files) }
         if dst { GlobalUnlock(copy) }
         GlobalFree(copy)
         return -2147024882
      }
      __memcpy(dst, src, size)
      GlobalUnlock(files)
      GlobalUnlock(copy)
      store32(out, 1, 0)
      store64(out, copy, 8)
      store64(out, 0, 16)
      return 0
   }
   fn _data_get_here(ptr self, ptr format, ptr medium) i32 { return -2147221404 }
   fn _data_canonical(ptr self, ptr input, ptr out) i32 {
      if !out { return -2147467261 }
      store64(out, 0, 8)
      return -2147467263
   }
   fn _data_set(ptr self, ptr format, ptr medium, i32 release) i32 { return -2147467263 }
   fn _data_enum(ptr self, u32 direction, ptr out) i32 {
      if !out { return -2147467261 }
      store64(out, 0, 0)
      if direction != 1 { return -2147467263 }
      def e = _new_format()
      if !e { return -2147024882 }
      store64(out, e, 0)
      return 0
   }
   fn _data_advise(ptr self, ptr format, u32 flags, ptr sink, ptr connection) i32 { return -2147221501 }
   fn _data_unadvise(ptr self, u32 connection) i32 { return -2147221501 }
   fn _data_enum_advise(ptr self, ptr out) i32 {
      if out { store64(out, 0, 0) }
      return -2147221501
   }
   fn _new_data(ptr files) ptr {
      def self = zalloc(24)
      if !self { return 0 }
      def table = zalloc(12 * 8)
      if !table { free(self) return 0 }
      store64(table, ole_file_drag._data_qi, 0)
      store64(table, ole_file_drag._data_addref, 8)
      store64(table, ole_file_drag._data_release, 16)
      store64(table, ole_file_drag._data_get, 24)
      store64(table, ole_file_drag._data_get_here, 32)
      store64(table, ole_file_drag._data_query, 40)
      store64(table, ole_file_drag._data_canonical, 48)
      store64(table, ole_file_drag._data_set, 56)
      store64(table, ole_file_drag._data_enum, 64)
      store64(table, ole_file_drag._data_advise, 72)
      store64(table, ole_file_drag._data_unadvise, 80)
      store64(table, ole_file_drag._data_enum_advise, 88)
      store64(self, table, 0)
      store64(self, 1, 8)
      store64(self, files, 16)
      return self
   }
   fn _source_qi(ptr self, ptr iid, ptr out) i32 { return _query(self, iid, out, 0x121) }
   fn _source_addref(ptr self) u32 { return _addref(self) }
   fn _source_release(ptr self) u32 { return _release(self) }
   fn _source_continue(ptr self, i32 escape, u32 keys) i32 {
      if escape != 0 { return 0x40101 }
      return (keys & 1) != 0 ? 0 : 0x40100
   }
   fn _source_feedback(ptr self, u32 effect) i32 { return 0x40102 }
   fn _new_source() ptr {
      def self = zalloc(16)
      if !self { return 0 }
      def table = zalloc(5 * 8)
      if !table { free(self) return 0 }
      store64(table, ole_file_drag._source_qi, 0)
      store64(table, ole_file_drag._source_addref, 8)
      store64(table, ole_file_drag._source_release, 16)
      store64(table, ole_file_drag._source_continue, 24)
      store64(table, ole_file_drag._source_feedback, 32)
      store64(self, table, 0)
      store64(self, 1, 8)
      return self
   }
}

fn start_file_drag(ptr owner, ptr uri_list, ptr effect_out) i32 {
   #windows {
      if !owner || !uri_list || !effect_out { return -2147024809 }
      store32(effect_out, 0, 0)
      def files = make_hdrop(uri_list)
      if !files { return -2147024809 }
      def init = OleInitialize(0)
      if init < 0 { GlobalFree(files) return init }
      def data = _new_data(files)
      def source = _new_source()
      if !data || !source {
         if data { _data_release(data) } else { GlobalFree(files) }
         if source { _source_release(source) }
         OleUninitialize()
         return -2147024882
      }
      def hr = DoDragDrop(data, source, 1, effect_out)
      _data_release(data)
      _source_release(source)
      OleUninitialize()
      return hr
   }
   #else { return -2147467263 }
   #endif
}
