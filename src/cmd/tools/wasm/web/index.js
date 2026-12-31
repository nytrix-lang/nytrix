// Mirror only live allocations into the optional NYR WebAssembly runtime.
// Slots are hints; obj_bits is an exact 1-bit-per-8-byte mirror in Wasm memory.
if (instance.exports.__ny_web_index) {
  memoryRef._nyIndexBase = instance.exports.__ny_web_index();
  if (instance.exports.__ny_web_canvas_size)
    memoryRef._canvasSizePtr = instance.exports.__ny_web_canvas_size();
  if (instance.exports.__ny_web_flt_range) {
    const info = instance.exports.__ny_web_flt_range();
    const u32 = new Uint32Array(memoryRef.memory.buffer, info, 2);
    memoryRef._fltBase = u32[0];
    memoryRef._fltEnd = u32[1];
  }
  if (instance.exports.__ny_web_flt_ranges)
    memoryRef._fltRangesPtr = instance.exports.__ny_web_flt_ranges();
  if (instance.exports.__ny_web_str_ranges)
    memoryRef._strRangesPtr = instance.exports.__ny_web_str_ranges();
  if (instance.exports.__ny_web_dict_gen)
    memoryRef._dictGenPtr = instance.exports.__ny_web_dict_gen();
  if (instance.exports.__ny_web_dict_key_gen)
    memoryRef._dictKeyGenPtr = instance.exports.__ny_web_dict_key_gen();
  if (instance.exports.__ny_web_cstr_cache)
    memoryRef._cstrCachePtr = instance.exports.__ny_web_cstr_cache();
  if (instance.exports.__ny_web_cstr_cache_vals)
    memoryRef._cstrCacheValsPtr = instance.exports.__ny_web_cstr_cache_vals();
  if (instance.exports.__ny_web_draw_state)
    memoryRef._drawStatePtr = instance.exports.__ny_web_draw_state();
  if (instance.exports.__ny_web_tbuf_ctl)
    memoryRef._tbufCtlPtr = instance.exports.__ny_web_tbuf_ctl();
  memoryRef._initDictCache = instance.exports.__ny_web_dict_cache || null;
  memoryRef._dictCacheV2 = Boolean(instance.exports.__ny_web_dict_cache_v2);
  memoryRef._initObjBits = instance.exports.__ny_web_obj_bits || null;
  memoryRef._pinFlt = instance.exports.__ny_web_pin_flt || null;
  memoryRef._gcSweep = instance.exports.__ny_web_gc_sweep || null;
  memoryRef._gcBegin = instance.exports.__ny_web_gc_begin || null;
  memoryRef._gcPropagate = instance.exports.__ny_web_gc_propagate || null;
  memoryRef._gcMarkPtr = instance.exports.__ny_web_gc_mark_ptr || null;
  memoryRef._gcFinish = instance.exports.__ny_web_gc_finish || null;
  memoryRef._gcRemTbuf = instance.exports.__ny_web_gc_rem_tbuf || null;
  if (!ny._nyIndexed) {
    const { markObject, unmarkObject, tbufWriteHeader, tbufSyncCount, isManagedObject } = ny;
    function setObjBit(ref, ptr, on) {
      if (!ref || ptr < 16 || (ptr & 7)) return;
      if (!ref._objBitsWasmPtr && ref._initObjBits) {
        const meta = ref._initObjBits() >>> 0;
        if (meta) {
          ny.u8(ref);
          const mi = meta >>> 2;
          ref._objBitsWasmPtr = ref._u32[mi];
          ref._objBitsWasmLen = ref._u32[mi + 1];
        }
      }
      const base = ref._objBitsWasmPtr;
      if (!base) return;
      const bit = ptr >>> 3;
      const byteIdx = bit >>> 3;
      if (byteIdx >= ref._objBitsWasmLen) return;
      const u8 = ny.u8(ref);
      if (on) u8[base + byteIdx] |= 1 << (bit & 7);
      else u8[base + byteIdx] &= ~(1 << (bit & 7));
    }
    function record(ref, ptr, stride, capacity) {
      if (!ref || !ref._nyIndexBase || ptr < 32 || (ptr & 7)) return;
      let view = ref._nyIndex;
      if (!view || !view.byteLength)
        view = ref._nyIndex = new Uint32Array(ref.memory.buffer, ref._nyIndexBase, 16384 * 3);
      const slot = ((ptr >>> 3) & 16383) * 3;
      if (stride < 0) {
        if (view[slot] === ptr) view[slot] = 0;
        return;
      }
      view[slot] = ptr;
      view[slot + 1] = stride >>> 0;
      view[slot + 2] = capacity >>> 0;
    }
    ny.dv = ref => {
      if (!ref._u8 || !ref._u8.byteLength) ny._refreshViews(ref);
      return ref._dv;
    };
    ny.isManagedObject = (ref, p) => {
      const managed = isManagedObject(ref, p);
      if (managed) {
        record(ref, p, 0, 0);
        setObjBit(ref, p, true);
      }
      return managed;
    };
    ny.tbufSyncCount = (ref, table) => {
      const count = tbufSyncCount(ref, table);
      if (table && table.hasHeader) {
        const s = (table.stride || 8) | (table.isTuple ? 0x80000000 : 0);
        record(ref, table.ptr, s, table.memCapacity);
      }
      return count;
    };
    ny.markObject = (ref, p) => {
      const value = markObject(ref, p);
      const addr = Number(p);
      record(ref, addr, 0, 0);
      setObjBit(ref, addr, true);
      return value;
    };
    ny.unmarkObject = (ref, p) => {
      const addr = Number(p);
      record(ref, addr, -1);
      setObjBit(ref, addr, false);
      return unmarkObject(ref, p);
    };
    ny.tbufWriteHeader = (ref, table) => {
      tbufWriteHeader(ref, table);
      if (!table || !table.hasHeader) return;
      if (table._nyPtr && table._nyPtr !== table.ptr) record(ref, table._nyPtr, -1);
      table._nyPtr = table.ptr;
      const s = (table.stride || 8) | (table.isTuple ? 0x80000000 : 0);
      record(ref, table.ptr, s, table.memCapacity);
    };
    ny._nyIndexed = true;
  }
}
