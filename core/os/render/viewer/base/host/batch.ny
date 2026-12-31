;; Keywords: viewer batch rect texture primitive os ui render
;; Batched rectangle and texture primitive drawing for fast UI overlays.
;; References:
;; - core.os.render
;; - core.os.render.viewer.interface.toolkit.gui
module core.os.render.viewer.base.host.batch(reset, shutdown, queued_count, flush, set_packet_recording, packet_recording, take_frame, begin_retained_group, end_retained_group, queue_retained_group, draw_frame, release_frame, queue_text, queue_text_transform, queue_text_center, queue_text_runs, queue_text_runs_flat_colors, queue_text_runs_flat_colors_shared, queue_text_runs_flat, queue_begin_frame, queue_ortho, queue_end_frame, queue_frame_capture, queue_line_2d, queue_lines_2d, queue_color_triangles, queue_color_tri_raw, queue_color_quad_raw, tri_begin, tri_put, tri_commit, queue_rect_rounded, queue_rect_rounded_lines_ex, queue_scissor_push, queue_scissor_pop, queue_rect, queue_sdf, queue_outline, checker, static_checker, release_static_checker, rgba_mesh, release_mesh, draw_mesh, draw_tex_uv, queue_rect_tex, queue_rect_tex_uv, queue_shader_rect)
use core
use core.alloc as alloc
use core.math as math
use core.os.render as gfx
use core.os (mutex_new, mutex_lock, mutex_unlock, mutex_free)
use core.os.render.viewer.base.shared (color_component as _color_component)
use core.os.render.viewer.graphics.geometry.matrix as rmat

;; Private packets append a signed radius to the five legacy lanes.
;; Zero is a flat quad, positive a rounded fill, negative a popup shadow.
def RECT_STRIDE = 32
def TEX_STRIDE = 52
def RECT_INITIAL_CAP = 1024
def RECT_SOFT_FLUSH = 32768
def TRI_INITIAL_CAP = 1536
def TRI_MAX_BATCH = 8190
def LINE_INITIAL_CAP = 128
def LINE_MAX_BATCH = 4096
def VERTEX_STRIDE = 64
def DEG_TO_RAD = 0.017453292519943295
mut ptr _rects = 0
mut int _cap = 0
mut int _count = 0
mut ptr _tex = 0
mut int _tex_cap = 0
mut int _tex_count = 0
mut ptr _tri_buf = 0
mut int _tri_cap = 0
mut int _tri_count = 0
mut ptr _line_buf = 0
mut int _line_buf_cap = 0
mut int _line_buf_count = 0
mut ptr _line_scratch = 0
mut int _line_scratch_cap = 0
mut int _shape_mode = 0
mut _last_rect_valid = false
mut _last_rect_x, _last_rect_y, _last_rect_w, _last_rect_h = 0.0, 0.0, 0.0, 0.0
mut _last_rect_color = 0
mut _packet_recording = false
mut list _frame_actions = []
def int FRAME_ARENA_COUNT = 2
def int FRAME_ARENA_CAP = 4194304
mut list _frame_arena_states = []
mut list _frame_arena_busy = []
mut int _frame_arena_active = -1
mut int _frame_retained_depth = 0
mut any _frame_arena_mutex = 0
mut bool _frame_copy_last_arena = false
mut _mesh_t = rmat.mat4_identity()
mut _mesh_r = rmat.mat4_identity()
mut _mesh_s = rmat.mat4_identity()
mut _mesh_tmp = rmat.mat4_identity()
mut _mesh_model = rmat.mat4_identity()
mut _mesh_ident = rmat.mat4_identity()

fn _frame_arenas_ensure() bool {
   if _frame_arena_states.len == FRAME_ARENA_COUNT { return true }
   if !_frame_arena_mutex { _frame_arena_mutex = mutex_new() }
   if !_frame_arena_mutex { return false }
   mut states = []
   mut busy = []
   mut int i = 0
   while i < FRAME_ARENA_COUNT {
      def arena = alloc.bump_allocator(FRAME_ARENA_CAP)
      states = states.append(arena.get(3, []))
      busy = busy.append(false)
      i += 1
   }
   _frame_arena_states, _frame_arena_busy = states, busy
   true
}

fn _frame_arena_claim() int {
   if !_frame_arenas_ensure() { _frame_arena_active = -1 return -1 }
   mutex_lock(_frame_arena_mutex)
   mut slot = -1
   mut i = 0
   while i < FRAME_ARENA_COUNT {
      if !bool(_frame_arena_busy.get(i, false)) { slot = i break }
      i += 1
   }
   if slot >= 0 { _frame_arena_busy[slot] = true }
   mutex_unlock(_frame_arena_mutex)
   _frame_arena_active = slot
   slot
}

fn _frame_arena_retire(int slot) {
   if slot < 0 || slot >= _frame_arena_states.len { return }
   if _frame_arena_mutex { mutex_lock(_frame_arena_mutex) }
   alloc.bump_reset(_frame_arena_states[slot])
   _frame_arena_busy[slot] = false
   if _frame_arena_mutex { mutex_unlock(_frame_arena_mutex) }
}

fn reset() any {
   "Drops queued rectangles without releasing the backing buffer."
   _count = 0
   _shape_mode = 0
   _tex_count = 0
   _tri_count = 0
   _line_buf_count = 0
   _last_rect_valid = false
}

fn shutdown() any {
   "Flushes and releases the rectangle batch backing buffer."
   flush()
   if _rects { free(_rects) }
   if _tex { free(_tex) }
   if _tri_buf { free(_tri_buf) }
   if _line_buf { free(_line_buf) }
   if _line_scratch { free(_line_scratch) }
   _rects, _cap, _count = 0, 0, 0
   _tex, _tex_cap, _tex_count = 0, 0, 0
   _tri_buf, _tri_cap, _tri_count = 0, 0, 0
   _line_buf, _line_buf_cap, _line_buf_count = 0, 0, 0
   _line_scratch, _line_scratch_cap = 0, 0
   _last_rect_valid = false
   _packet_recording = false
}

fn set_packet_recording(bool enabled) any {
   "When enabled, queue overflow never falls back to drawing on the producer thread; callers must handle a false queue result."
   _packet_recording = enabled
}

fn packet_recording() bool {
   "Reports whether drawing commands are currently being recorded into owned frame packets."
   _packet_recording
}

fn queued_count() int {
   "Returns queued rectangle count."
   _count + _tex_count + _tri_count + _line_buf_count
}

fn _reserve(int need) bool {
   if need<=0 || need>16777216 { return false }
   if _rects && need <= _cap { return true }
   mut int cap = RECT_INITIAL_CAP
   if _cap>0 { cap=_cap }
   while cap < need { cap = cap * 2 }
   def int bytes = cap * RECT_STRIDE
   def ptr p = _rects ? realloc(_rects, bytes) : malloc(bytes)
   if !p { return false }
   _rects, _cap = p, cap
   true
}

fn _reserve_tex(int need) bool {
   if need<=0 || need>16777216 { return false }
   if _tex && need <= _tex_cap { return true }
   mut int cap = RECT_INITIAL_CAP
   if _tex_cap>0 { cap=_tex_cap }
   while cap < need { cap = cap * 2 }
   def int bytes = cap * TEX_STRIDE
   def ptr p = _tex ? realloc(_tex, bytes) : malloc(bytes)
   if !p { return false }
   _tex, _tex_cap = p, cap
   true
}

@inline
fn _write(int idx, f64 x, f64 y, f64 w, f64 h, int color) any {
   def ptr base = _rects
   def ptr rec = base + idx * RECT_STRIDE
   store32_f32(rec, float(x), 0)
   store32_f32(rec, float(y), 4)
   store32_f32(rec, float(w), 8)
   store32_f32(rec, float(h), 12)
   store32(rec, int(color), 16)
   store32_f32(rec, 0.0, 20)
   store32(rec, 0, 24)
   store32_f32(rec, 0.0, 28)
}

@inline
fn _write_ex(int idx, f64 x, f64 y, f64 w, f64 h, int color, f64 radius, int mode, f64 thickness) any {
   def ptr base = _rects
   def ptr rec = base + idx * RECT_STRIDE
   store32_f32(rec, float(x), 0)
   store32_f32(rec, float(y), 4)
   store32_f32(rec, float(w), 8)
   store32_f32(rec, float(h), 12)
   store32(rec, int(color), 16)
   store32_f32(rec, float(radius), 20)
   store32(rec, mode, 24)
   store32_f32(rec, float(thickness), 28)
}

@inline
fn _write_tex(
   int idx, f64 x, f64 y, f64 w, f64 h, int tex_id,
   f64 u1, f64 v1, f64 u2, f64 v2,
   f64 r, f64 g, f64 b, f64 a
) any {
   def ptr base = _tex
   def ptr rec = base + idx * TEX_STRIDE
   store32_f32(rec, float(x), 0)
   store32_f32(rec, float(y), 4)
   store32_f32(rec, float(w), 8)
   store32_f32(rec, float(h), 12)
   store32_f32(rec, float(u1), 16)
   store32_f32(rec, float(v1), 20)
   store32_f32(rec, float(u2), 24)
   store32_f32(rec, float(v2), 28)
   store32_f32(rec, float(r), 32)
   store32_f32(rec, float(g), 36)
   store32_f32(rec, float(b), 40)
   store32_f32(rec, float(a), 44)
   store32(rec, int(tex_id), 48)
}

@jit
fn _flush_tex() int {
   if _tex_count <= 0 || !_tex {
      _tex_count = 0
      return 0
   }
   def n = _tex_count
   _tex_count = 0
   mut i = 0
   while i < n {
      def rec = _tex + i * TEX_STRIDE
      gfx.draw_rect_tex_uv(
         load32_f32(rec, 0), load32_f32(rec, 4),
         load32_f32(rec, 8), load32_f32(rec, 12),
         load32(rec, 48),
         load32_f32(rec, 16), load32_f32(rec, 20),
         load32_f32(rec, 24), load32_f32(rec, 28),
         load32_f32(rec, 32), load32_f32(rec, 36),
         load32_f32(rec, 40), load32_f32(rec, 44)
      )
      i += 1
   }
   n
}

@jit
fn _draw_rect_run(ptr data,int count) {
   ;; Both immediate and retained playback must preserve painter order.
   ;; Flat and rounded records share the SDF pipeline (radius 0 is exact solid),
   ;; avoiding a pipeline flush between adjacent shapes; shadows stay separate.
   mut start=0
   mut i=0
   while i<count {
      def rec=ptr_add(data,i*RECT_STRIDE)
      def radius=load32_f32(rec,20)
      if radius<0.0 {
         if i>start { gfx.draw_rects_sdf_ptr(ptr_add(data,start*RECT_STRIDE),i-start,RECT_STRIDE) }
         def x,y=load32_f32(rec,0),load32_f32(rec,4)
         def w,h=load32_f32(rec,8),load32_f32(rec,12)
         def color=load32(rec,16)
         gfx.draw_rect_rounded_shadow_sdf(x,y,w,h,-radius,-radius,0.0,-0.4*radius,color)
         start=i+1
      }
      i+=1
   }
   if start<count { gfx.draw_rects_sdf_ptr(ptr_add(data,start*RECT_STRIDE),count-start,RECT_STRIDE) }
}

fn _reserve_tri(int need) bool {
   if need <= 0 || need > TRI_MAX_BATCH { return false }
   if _tri_buf && need <= _tri_cap { return true }
   def int old_cap = _tri_buf ? _tri_cap : 0
   mut int cap = TRI_INITIAL_CAP
   if old_cap > 0 { cap = old_cap }
   while cap < need { cap = cap * 2 }
   if cap > TRI_MAX_BATCH { cap = TRI_MAX_BATCH }
   def int bytes = cap * VERTEX_STRIDE
   def ptr p = _tri_buf ? realloc(_tri_buf, bytes) : malloc(bytes)
   if !p { return false }
   mut int idx = old_cap
   while idx < cap {
      def ptr o = p + idx * VERTEX_STRIDE
      store32_f32(o, 0.0, 8)
      store32_f32(o, 0.0, 12)
      store32_f32(o, 0.0, 16)
      store32_f32(o, 0.0, 24)
      store32_f32(o, 0.0, 28)
      store32_f32(o, 1.0, 32)
      store32_f32(o, 1.0, 36)
      store32_f32(o, 0.0, 40)
      store32_f32(o, 0.0, 44)
      store32_f32(o, 1.0, 48)
      store32_f32(o, 0.0, 52)
      store32_f32(o, 0.0, 56)
      store32(o, 0, 60)
      idx += 1
   }
   _tri_buf, _tri_cap = p, cap
   true
}

fn _reserve_lines(int need) bool {
   if need <= 0 || need > LINE_MAX_BATCH { return false }
   if _line_buf && need <= _line_buf_cap { return true }
   mut int cap = LINE_INITIAL_CAP
   if _line_buf_cap > 0 { cap = _line_buf_cap }
   while cap < need { cap = cap * 2 }
   if cap > LINE_MAX_BATCH { cap = LINE_MAX_BATCH }
   def int bytes = cap * 24
   def ptr p = _line_buf ? realloc(_line_buf, bytes) : malloc(bytes)
   if !p { return false }
   _line_buf, _line_buf_cap = p, cap
   true
}

@jit
fn _flush_lines() int {
   if _line_buf_count <= 0 || !_line_buf {
      _line_buf_count = 0
      return 0
   }
   def int n = int(_line_buf_count)
   _line_buf_count = 0
   if _packet_recording {
      def int bytes = n * 24
      def ptr copy = malloc(bytes)
      if !copy { return 0 }
      __copy_mem(copy, _line_buf, bytes)
      _frame_actions = __append(_frame_actions, [18, copy, n])
      return n
   }
   gfx.draw_lines_2d_fast_ptr(_line_buf, n, 24)
}

@jit
fn _flush_tris() int {
   if _tri_count <= 0 || !_tri_buf {
      _tri_count = 0
      return 0
   }
   def int n = int(_tri_count)
   _tri_count = 0
   if _packet_recording {
      def int bytes = n * VERTEX_STRIDE
      def ptr copy = malloc(bytes)
      if !copy { return 0 }
      __copy_mem(copy, _tri_buf, bytes)
      _frame_actions = __append(_frame_actions, [20, copy, n])
      return n
   }
   _=gfx.draw_vertices(_tri_buf, n, -1)
   n
}

@jit
@effects(all)
fn flush() int {
   "Submits queued packed rectangles/textures and returns the submitted count. Packet recording leaves commands queued for take_frame."
   if _packet_recording { return _seal_records() }
   mut int total = 0
   if _tri_count > 0 { total += _flush_tris() }
   if _line_buf_count > 0 { total += _flush_lines() }
   def int n = int(_count)
   def int mode = int(_shape_mode)
   def ptr rects = _rects
   _count = 0
   _shape_mode = 0
   if n>0 && rects {
      if mode == 0 {
         if gfx.get_active_backend() == gfx.BACKEND_VK { _=gfx.draw_rects_sdf_ptr(rects,n,RECT_STRIDE) }
         else { _=gfx.draw_rects_fast_ptr(rects,n,RECT_STRIDE) }
      }
      elif mode == 1 { _=gfx.draw_rects_sdf_ptr(rects,n,RECT_STRIDE) }
      else { _draw_rect_run(rects,n) }
   }
   _last_rect_valid = false
   if _tex_count > 0 { return total + n + _flush_tex() }
   total + n
}

fn _copy_records(ptr src, int count, int stride) ptr {
   if count <= 0 { return 0 }
   def int bytes = count * stride
   mut ptr dst = 0
   _frame_copy_last_arena = false
   if _frame_arena_active >= 0 && _frame_retained_depth == 0 {
      dst = alloc.bump_alloc(_frame_arena_states[_frame_arena_active], bytes)
      _frame_copy_last_arena = bool(dst)
   }
   if !dst { dst = malloc(bytes) }
   if !dst { return 0 }
   ;; Validate both spans and copy every 32-bit lane, including packed
   ;; colors, signed radii and texture IDs, before publishing the frame.
   if copy_strided32(dst, stride, src, stride, count, stride / 4) { return dst }
   if !_frame_copy_last_arena { free(dst) }
   0
}

@effects(all)
fn _take_segment() list {
   def int rect_count = _count
   def int tex_count = _tex_count
   def ptr rect_packet = _copy_records(_rects, rect_count, RECT_STRIDE)
   def bool rect_in_arena = _frame_copy_last_arena
   if rect_count > 0 && !rect_packet { return [] }
   def ptr tex_packet = _copy_records(_tex, tex_count, TEX_STRIDE)
   def bool tex_in_arena = _frame_copy_last_arena
   if tex_count > 0 && !tex_packet {
      if rect_packet && !rect_in_arena { free(rect_packet) }
      return []
   }
   ;; Keep all three flags numeric. In a mixed boolean/integer literal
   ;; native builds can decode an odd count as a tagged value (167 -> 83).
   def int shaped = _shape_mode
   _count, _tex_count = 0, 0
   _last_rect_valid = false
   _shape_mode = 0
   [rect_packet, rect_count, tex_packet, tex_count, shaped, rect_in_arena ? 1 : 0, tex_in_arena ? 1 : 0]
}

@effects(all)
fn _seal_records() int {
   mut int total = 0
   if _tri_count > 0 { total += _flush_tris() }
   if _line_buf_count > 0 { total += _flush_lines() }
   if _count == 0 && _tex_count == 0 { return total }
   def list segment = _take_segment()
   if segment.len == 0 { return total }
   _frame_actions = __append(_frame_actions, [0, segment])
   total + int(segment.get(1, 0)) + int(segment.get(3, 0))
}

fn take_frame() list {
   "Seals queued commands into an ordered frame packet. Owned rectangle and texture storage must be released after consumption; texture handles are borrowed."
   _seal_records()
   def packet = _frame_actions
   _frame_actions = []
   packet
}

fn begin_retained_group() list {
   "Suspends the current packet while recording an independent group of drawing actions. Requires packet recording."
   _frame_retained_depth += 1
   take_frame()
}

fn end_retained_group(list outer) list {
   "Returns the newly recorded group and restores the enclosing frame packet. The caller owns the group."
   def group = take_frame()
   _frame_retained_depth = max(0, _frame_retained_depth - 1)
   _frame_actions = outer
   group
}

fn queue_retained_group(list group) bool {
   "Queues an immutable caller-owned group. The caller must keep it alive until every referencing frame has finished."
   if !_packet_recording { return false }
   flush()
   if group.len > 0 { _frame_actions = __append(_frame_actions, [15, group]) }
   true
}

fn _draw_segment(list segment) int {
   def ptr rects = segment.get(0, 0)
   def int rect_count = int(segment.get(1, 0))
   def ptr textures = segment.get(2, 0)
   def int texture_count = int(segment.get(3, 0))
   mut drawn = 0
   if rect_count > 0 && rects {
      def int shape_mode = int(segment.get(4, 0))
      if shape_mode == 0 {
         if gfx.get_active_backend() == gfx.BACKEND_VK { gfx.draw_rects_sdf_ptr(rects,rect_count,RECT_STRIDE) }
         else { gfx.draw_rects_fast_ptr(rects,rect_count,RECT_STRIDE) }
      }
      elif shape_mode == 1 { gfx.draw_rects_sdf_ptr(rects,rect_count,RECT_STRIDE) }
      else { _draw_rect_run(rects, rect_count) }
      drawn += rect_count
   }
   mut i = 0
   while textures && i < texture_count {
      def rec = textures + i * TEX_STRIDE
      gfx.draw_rect_tex_uv(
         load32_f32(rec, 0), load32_f32(rec, 4), load32_f32(rec, 8), load32_f32(rec, 12),
         load32(rec, 48), load32_f32(rec, 16), load32_f32(rec, 20),
         load32_f32(rec, 24), load32_f32(rec, 28), load32_f32(rec, 32),
         load32_f32(rec, 36), load32_f32(rec, 40), load32_f32(rec, 44)
      )
      i += 1
   }
   drawn + i
}

fn draw_frame(list packet) int {
   "Draws an ordered owned packet on the render thread. Call release_frame after consumption."
   mut drawn = 0
   for action in packet {
      def kind = int(action.get(0, -1))
      if kind == 0 {
         drawn += _draw_segment(action.get(1, []))
      } elif kind == 1 {
         if gfx.draw_text(int(action.get(1, 0)), action.get(2, ""), float(action.get(3, 0.0)), float(action.get(4, 0.0)), action.get(5, gfx.WHITE), float(action.get(6, 0.0))) { drawn += 1 }
      } elif kind == 2 {
         def font = int(action.get(1, 0))
         def label = action.get(2, "")
         def width = float(gfx.measure_text_fast(font, label).get(0, 0.0))
         if gfx.draw_text(font, label, float(action.get(3, 0.0)) - width * 0.5, float(action.get(4, 0.0)), action.get(5, gfx.WHITE)) { drawn += 1 }
      } elif kind == 3 {
         if gfx.draw_text_runs(int(action.get(1, 0)), action.get(2, [])) { drawn += 1 }
      } elif kind == 4 {
         if gfx.draw_text_runs_flat_colors(int(action.get(1, 0)), action.get(2, [])) { drawn += 1 }
      } elif kind == 5 {
         if gfx.draw_text_runs_flat(int(action.get(1, 0)), action.get(2, []), action.get(3, gfx.WHITE)) { drawn += 1 }
      } elif kind == 6 {
         if !gfx.begin_frame_clear(action.get(1, [0.0, 0.0, 0.0, 1.0])) { return -1 }
      } elif kind == 7 {
         def viewport = action.get(1, [0.0, 0.0, 1.0, 1.0])
         gfx.set_ortho_2d(float(viewport.get(0, 0.0)), float(viewport.get(1, 1.0)), float(viewport.get(2, 0.0)), float(viewport.get(3, 1.0)))
      } elif kind == 8 {
         if !gfx.end_frame() { return -2 }
      } elif kind == 9 {
         gfx.request_frame_capture()
      } elif kind == 10 {
         gfx.draw_line_2d(float(action.get(1, 0.0)), float(action.get(2, 0.0)), float(action.get(3, 0.0)), float(action.get(4, 0.0)), action.get(5, gfx.WHITE), float(action.get(6, 1.0)))
         drawn += 1
      } elif kind == 11 {
         gfx.draw_rect_rounded(float(action.get(1, 0.0)), float(action.get(2, 0.0)), float(action.get(3, 0.0)), float(action.get(4, 0.0)), float(action.get(5, 0.0)), action.get(6, gfx.WHITE), int(action.get(7, 24)))
         drawn += 1
      } elif kind == 12 {
         gfx.draw_rect_rounded_lines_ex(action.get(1, []), float(action.get(2, 0.0)), int(action.get(3, 24)), float(action.get(4, 1.0)), action.get(5, gfx.WHITE))
         drawn += 1
      } elif kind == 13 {
         gfx.scissor_push(float(action.get(1, 0.0)), float(action.get(2, 0.0)), float(action.get(3, 0.0)), float(action.get(4, 0.0)))
      } elif kind == 14 {
         gfx.scissor_pop()
      } elif kind == 15 {
         def result = draw_frame(action.get(1, []))
         if result < 0 { return result }
         drawn += result
      } elif kind == 16 {
         if _draw_color_triangles(action.get(1,[])) { drawn+=1 }
      } elif kind == 17 {
         if gfx.draw_shader_rect(float(action[1]),float(action[2]),float(action[3]),float(action[4]),action[5],action[6],int(action[7]),64) { drawn+=1 }
      } elif kind == 18 {
         drawn+=gfx.draw_lines_2d_fast_ptr(action.get(1,0),int(action.get(2,0)),24)
      } elif kind == 19 {
         if _draw_text_transform(action.get(1,[])) { drawn+=1 }
      } elif kind == 20 {
         if gfx.draw_vertices(action.get(1,0),int(action.get(2,0)),-1) { drawn+=1 }
      }
   }
   drawn
}

fn release_frame(list packet) any {
   "Releases owned packet buffers after consumption. Retained groups are released separately by their owner."
   mut int arena_slot = -1
   for action in packet {
      def int kind=int(action.get(0,-1))
      if kind==21 { arena_slot=int(action.get(1,-1)) continue }
      if kind==18 || kind==20 {
         def ptr buf=action.get(1,0)
         if buf { free(buf) }
         continue
      }
      if kind!=0 { continue }
      def segment = action.get(1, [])
      def rects, textures = segment.get(0, 0), segment.get(2, 0)
      if rects && !bool(segment.get(5, false)) { free(rects) }
      if textures && !bool(segment.get(6, false)) { free(textures) }
   }
   _frame_arena_retire(arena_slot)
   0
}

fn _copy_runs(list runs) list {
   mut out = []
   for run in runs { out = __append(out, run) }
   out
}

fn queue_text(int font, any text, f64 x, f64 y, any color=gfx.WHITE, f64 letter_spacing=0.0) bool {
   flush()
   if !_packet_recording { return gfx.draw_text(font, text, x, y, color, letter_spacing) }
   _frame_actions = __append(_frame_actions, [1, font, text, x, y, color, letter_spacing])
   true
}

@noinline
@effects(all)
fn _draw_text_transform(list args) bool {
   if args.len!=11 { return false }
   gfx.draw_text_transformed(int(args[0]),to_str(args[1]),float(args[2]),float(args[3]),float(args[4]),int(args[5]),float(args[6]),float(args[7]),float(args[8]),args[9],args[10])
}

fn queue_text_transform(list args) bool {
   "Retains a managed text pose, not a texture or a borrowed native pointer."
   if args.len!=11 { return false }
   flush()
   if !_packet_recording { return _draw_text_transform(args) }
   _frame_actions=__append(_frame_actions,[19,args])
   true
}

fn queue_text_center(int font, any text, f64 cx, f64 y, any color=gfx.WHITE) bool {
   flush()
   if !_packet_recording {
      def width = float(gfx.measure_text_fast(font, text).get(0, 0.0))
      return gfx.draw_text(font, text, cx - width * 0.5, y, color)
   }
   _frame_actions = __append(_frame_actions, [2, font, text, cx, y, color])
   true
}

fn queue_text_runs(int font, list runs) bool {
   flush()
   if !_packet_recording { return gfx.draw_text_runs(font, runs) }
   _frame_actions = __append(_frame_actions, [3, font, _copy_runs(runs)])
   true
}

@jit
fn queue_text_runs_flat_colors(int font, list runs) bool {
   flush()
   if !_packet_recording { return gfx.draw_text_runs_flat_colors(font, runs) }
   _frame_actions = __append(_frame_actions, [4, font, _copy_runs(runs)])
   true
}

fn queue_text_runs_flat_colors_shared(int font, list runs) bool {
   "Queues an immutable run list by reference. The caller must not mutate it while any frame packet can still use it."
   flush()
   if !_packet_recording { return gfx.draw_text_runs_flat_colors(font, runs) }
   _frame_actions = __append(_frame_actions, [4, font, runs])
   true
}

fn queue_text_runs_flat(int font, list runs, any color) bool {
   flush()
   if !_packet_recording { return gfx.draw_text_runs_flat(font, runs, color) }
   _frame_actions = __append(_frame_actions, [5, font, _copy_runs(runs), color])
   true
}

fn queue_begin_frame(any clear_color) bool {
   if _packet_recording && _frame_arena_active < 0 { _frame_arena_claim() }
   flush()
   _frame_actions = __append(_frame_actions, [6, clear_color])
   true
}

fn queue_ortho(f64 left, f64 right, f64 bottom, f64 top) any {
   flush()
   _frame_actions = __append(_frame_actions, [7, [left, right, bottom, top]])
}

fn queue_end_frame() any {
   flush()
   _frame_actions = __append(_frame_actions, [8])
   if _packet_recording && _frame_arena_active >= 0 && _frame_retained_depth == 0 {
      _frame_actions = __append(_frame_actions, [21, _frame_arena_active])
      _frame_arena_active = -1
   }
}

fn queue_frame_capture() any {
   flush()
   _frame_actions = __append(_frame_actions, [9])
}

fn queue_shader_rect(f64 x,f64 y,f64 w,f64 h,any pipe,any data,int size) bool {
   "The packet retains managed constant bytes. The caller owns the pipeline until playback finishes."
   if !pipe || !data || w<=0.0 || h<=0.0 || size<=0 || size>data.len { return false }
   flush()
   if !_packet_recording { return gfx.draw_shader_rect(x,y,w,h,pipe,data,size,64) }
   _frame_actions=__append(_frame_actions, [17,x,y,w,h,pipe,data,size])
   true
}

fn queue_rect_tex(int texture, f64 x, f64 y, f64 w, f64 h, any tint=gfx.WHITE) bool {
   ;; Texture records share the ordered texture queue. Solids flush it before
   ;; appending after textures, and text/flush drains both in painter order.
   draw_tex_uv(x, y, w, h, texture, 0.0, 0.0, 1.0, 1.0, _color_component(tint, 0), _color_component(tint, 1), _color_component(tint, 2), _color_component(tint, 3))
}

fn queue_rect_tex_uv(f64 x, f64 y, f64 w, f64 h, int texture, f64 u1, f64 v1, f64 u2, f64 v2, f64 r=1.0, f64 g=1.0, f64 b=1.0, f64 a=1.0) bool {
   draw_tex_uv(x, y, w, h, texture, u1, v1, u2, v2, r, g, b, a)
}

@jit
fn queue_line_2d(f64 x1, f64 y1, f64 x2, f64 y2, any color, f64 thickness=0.02) bool {
   if _tri_count > 0 || _count > 0 || _tex_count > 0 { flush() }
   if !(abs(x1) <= 10000000.0 && abs(y1) <= 10000000.0 && abs(x2) <= 10000000.0 && abs(y2) <= 10000000.0 && thickness > 0.0 && thickness <= 4096.0) {
      if !_packet_recording { return gfx.draw_line_2d(x1, y1, x2, y2, color, thickness) }
      _frame_actions = __append(_frame_actions, [10, x1, y1, x2, y2, color, thickness])
      return true
   }
   if _line_buf_count >= LINE_MAX_BATCH { _flush_lines() }
   if !_reserve_lines(_line_buf_count + 1) {
      if !_packet_recording { return gfx.draw_line_2d(x1, y1, x2, y2, color, thickness) }
      _frame_actions = __append(_frame_actions, [10, x1, y1, x2, y2, color, thickness])
      return true
   }
   def ptr rec = _line_buf + _line_buf_count * 24
   store32_f32(rec, x1, 0)
   store32_f32(rec, y1, 4)
   store32_f32(rec, x2, 8)
   store32_f32(rec, y2, 12)
   store32_f32(rec, thickness, 16)
   store32(rec, _queue_color_u32(color), 20)
   _line_buf_count += 1
   true
}

fn queue_lines_2d(list segments) bool {
   "Queues [x1,y1,x2,y2,color,width] segments as one owned packed stream."
   def int count=segments.len
   if count==0 { return true }
   if count>1048576 { return false }
   mut ptr p=0
   if !_packet_recording {
      if count>_line_scratch_cap || !_line_scratch {
         mut int next_cap=128
         if _line_scratch_cap>0 { next_cap=_line_scratch_cap }
         while next_cap<count { next_cap=next_cap*2 }
         def ptr grown=_line_scratch ? realloc(_line_scratch,next_cap*24) : malloc(next_cap*24)
         if !grown { return false }
         _line_scratch, _line_scratch_cap = grown, next_cap
      }
      p=_line_scratch
   } else {
      p=malloc(count*24)
      if !p { return false }
   }
   for i in range(count) {
      def row=segments[i]
      if !is_list(row) || row.len!=6 {
         if _packet_recording { free(p) }
         return false
      }
      def ptr rec=ptr_add(p,i*24)
      def f64 x1=float(row[0]),y1=float(row[1]),x2=float(row[2]),y2=float(row[3]),width=float(row[5])
      if !(abs(x1)<=10000000.0 && abs(y1)<=10000000.0 && abs(x2)<=10000000.0 && abs(y2)<=10000000.0 && width>0.0 && width<=4096.0) {
         if _packet_recording { free(p) }
         return false
      }
      store32_f32(rec,x1,0)
      store32_f32(rec,y1,4)
      store32_f32(rec,x2,8)
      store32_f32(rec,y2,12)
      store32_f32(rec,width,16)
      store32(rec,_queue_color_u32(row[4]),20)
   }
   flush()
   if !_packet_recording {
      def int drawn=gfx.draw_lines_2d_fast_ptr(p,count,24)
      return drawn==count
   }
   _frame_actions=__append(_frame_actions,[18,p,count])
   true
}

@jit
fn tri_begin(int needed_verts) ptr {
   "Reserves contiguous pre-initialized vertices in the native triangle staging buffer."
   if needed_verts <= 0 || needed_verts > TRI_MAX_BATCH { return 0 }
   if _count > 0 || _tex_count > 0 || _line_buf_count > 0 { flush() }
   if _tri_count + needed_verts > TRI_MAX_BATCH { _flush_tris() }
   if !_reserve_tri(_tri_count + needed_verts) { return 0 }
   _tri_buf + _tri_count * VERTEX_STRIDE
}

@inline
@jit
fn tri_put(ptr base, int idx, f64 x, f64 y, int c) any {
   def ptr o = base + idx * VERTEX_STRIDE
   store32_f32(o, x, 0)
   store32_f32(o, y, 4)
   store32(o, c, 20)
   0
}

@inline
@jit
fn tri_commit(int verts) any {
   _tri_count += verts
   0
}

@jit
fn queue_color_tri_raw(f64 x0, f64 y0, int c0, f64 x1, f64 y1, int c1, f64 x2, f64 y2, int c2) bool {
   "Queues one interpolated colored triangle into the reusable native staging buffer."
   def ptr b = tri_begin(3)
   if !b { return false }
   tri_put(b, 0, x0, y0, c0)
   tri_put(b, 1, x1, y1, c1)
   tri_put(b, 2, x2, y2, c2)
   tri_commit(3)
   true
}

@jit
fn queue_color_quad_raw(
   f64 x0, f64 y0, int c0,
   f64 x1, f64 y1, int c1,
   f64 x2, f64 y2, int c2,
   f64 x3, f64 y3, int c3
) bool {
   "Queues one interpolated colored quad (2 triangles) into the reusable native staging buffer."
   def ptr b = tri_begin(6)
   if !b { return false }
   tri_put(b, 0, x0, y0, c0)
   tri_put(b, 1, x1, y1, c1)
   tri_put(b, 2, x2, y2, c2)
   tri_put(b, 3, x0, y0, c0)
   tri_put(b, 4, x2, y2, c2)
   tri_put(b, 5, x3, y3, c3)
   tri_commit(6)
   true
}

fn _draw_color_triangles(list vertices) bool {
   def count=vertices.len/3
   if count<=0 || count>8192 || vertices.len%9!=0 { return false }
   def ptr p=malloc(count*VERTEX_STRIDE)
   if !p { return false }
   mut i=0
   while i<count {
      def o=i*3
      _put_vertex(p,i,float(vertices[o]),float(vertices[o+1]),0.0,0.0,int(vertices[o+2]),0)
      i+=1
   }
   def ok=gfx.draw_vertices(p,count,-1)
   free(p)
   ok
}

fn queue_color_triangles(list vertices) bool {
   "Submits flat x,y,packed-RGBA triples as interpolated triangles, in painter order. The list is immutable after submission."
   def int count=vertices.len/3
   if count<=0 || vertices.len%9!=0 || count>8192 { return false }
   if _count > 0 || _tex_count > 0 || _line_buf_count > 0 { flush() }
   if count > TRI_MAX_BATCH {
      _flush_tris()
      if !_packet_recording { return _draw_color_triangles(vertices) }
      _frame_actions=__append(_frame_actions, [16,vertices])
      return true
   }
   if _tri_count + count > TRI_MAX_BATCH { _flush_tris() }
   if !_reserve_tri(_tri_count + count) { return false }
   def int base = _tri_count
   mut i = 0
   while i < count {
      def o = i * 3
      _put_vertex(_tri_buf, base + i, float(vertices[o]), float(vertices[o+1]), 0.0, 0.0, int(vertices[o+2]), 0)
      i += 1
   }
   _tri_count = base + count
   true
}

fn _queue_color_u32(any color) int {
   if is_int(color) { return int(color) }
   gfx.color_pack(
      _color_component(color, 0),
      _color_component(color, 1),
      _color_component(color, 2),
      _color_component(color, 3)
   )
}

fn queue_rect_rounded(f64 x, f64 y, f64 w, f64 h, f64 radius, any color, int segments=24) bool {
   ;; Route rounded fills through the packed SDF rect queue so consecutive
   ;; flex cards/buttons and regular widgets stay in one batch.
   if radius <= 0.0 { return queue_rect(x, y, w, h, _queue_color_u32(color)) }
   queue_sdf(x, y, w, h, radius, _queue_color_u32(color))
}

@jit
fn queue_rect_rounded_lines_ex(any rect, f64 radius, int segments, f64 thickness, any color) bool {
   if _tri_count > 0 { _flush_tris() }
   if _line_buf_count > 0 { _flush_lines() }
   def x, y = float(rect.get(0, 0.0)), float(rect.get(1, 0.0))
   def w, h = float(rect.get(2, 0.0)), float(rect.get(3, 0.0))
   if w <= 0.0 || h <= 0.0 || thickness <= 0.0 { return true }
   if radius < 0.0 { radius = 0.0 }
   def max_r = min(w, h) * 0.5
   if radius > max_r { radius = max_r }
   if !_reserve(_count + 1) { return false }
   _write_ex(_count, x, y, w, h, _queue_color_u32(color), radius, 1, thickness)
   if _shape_mode == 0 { _shape_mode = 1 }
   _count += 1
   _last_rect_valid = false
   if !_packet_recording && _count >= RECT_SOFT_FLUSH { flush() }
   true
}

@jit
fn queue_scissor_push(f64 x, f64 y, f64 w, f64 h) bool {
   flush()
   if !_packet_recording { return gfx.scissor_push(x, y, w, h) }
   _frame_actions = __append(_frame_actions, [13, x, y, w, h])
   true
}

@jit
fn queue_scissor_pop() bool {
   flush()
   if !_packet_recording { return gfx.scissor_pop() }
   _frame_actions = __append(_frame_actions, [14])
   true
}

@jit
fn queue_sdf(f64 x,f64 y,f64 w,f64 h,f64 radius,int color) bool {
   "Record a shaped quad in the same raw buffer as its straight neighbors."
   if _tri_count > 0 { _flush_tris() }
   if _line_buf_count > 0 { _flush_lines() }
   if _tex_count>0 { flush() }
   if w<=0.0 || h<=0.0 { return true }
   if radius==0.0 { return queue_rect(x,y,w,h,color) }
   if !_reserve(_count+1) { return false }
   _write_ex(_count,x,y,w,h,color,radius,0,0.0)
   if radius < 0.0 { _shape_mode = 2 }
   elif _shape_mode == 0 { _shape_mode = 1 }
   _count+=1
   _last_rect_valid=false
   if !_packet_recording && _count>=RECT_SOFT_FLUSH { flush() }
   true
}

@jit
fn queue_rect(f64 x, f64 y, f64 w, f64 h, int color) bool {
   "Queues one packed solid rectangle."
   if w <= 0.0 || h <= 0.0 { return true }
   if _tri_count > 0 { _flush_tris() }
   if _line_buf_count > 0 { _flush_lines() }
   if _tex_count>0 { flush() }
   if _last_rect_valid && color == _last_rect_color &&
   abs(x - _last_rect_x) <= 0.000001 &&
   abs(y - _last_rect_y) <= 0.000001 &&
   abs(w - _last_rect_w) <= 0.000001 &&
   abs(h - _last_rect_h) <= 0.000001{
      return true
   }
   if !_reserve(_count + 1) {
      if _packet_recording { return false }
      gfx.draw_rect_fast(x, y, w, h, color)
      return true
   }
   _write(_count, x, y, w, h, color)
   _count += 1
   _last_rect_valid = true
   _last_rect_x, _last_rect_y = x, y
   _last_rect_w, _last_rect_h = w, h
   _last_rect_color = color
   if !_packet_recording && _count >= RECT_SOFT_FLUSH { flush() }
   true
}

fn queue_outline(f64 x, f64 y, f64 w, f64 h, int color) bool {
   "Queues a 1px outline as four packed solid rectangles."
   if _tri_count > 0 { _flush_tris() }
   if _line_buf_count > 0 { _flush_lines() }
   if _tex_count>0 { flush() }
   if w <= 0.0 || h <= 0.0 { return true }
   if !_reserve(_count + 4) {
      if _packet_recording { return false }
      flush()
      gfx.draw_rect_outline_fast(x, y, w, h, color)
      return true
   }
   _write(_count, x, y, w, 1.0, color)
   _write(_count + 1, x, y + h - 1.0, w, 1.0, color)
   _write(_count + 2, x, y, 1.0, h, color)
   _write(_count + 3, x + w - 1.0, y, 1.0, h, color)
   _count += 4
   if !_packet_recording && _count >= RECT_SOFT_FLUSH { flush() }
   true
}

@jit
fn checker(f64 world_left, f64 world_top, f64 sw, f64 sh, f64 cell, int color_a, int color_b) int {
   "Draws a camera-aligned checkerboard through the packed rectangle batch."
   if sw <= 0.0 || sh <= 0.0 || cell <= 0.0 { return 0 }
   flush()
   def start_col, start_row = int(math.floor(world_left / cell)) - 1, int(math.floor(world_top / cell)) - 1
   def end_col = int(math.floor((world_left + sw) / cell)) + 2
   def end_row = int(math.floor((world_top + sh) / cell)) + 2
   def need = int(math.max(1, (end_col - start_col + 1) * (end_row - start_row + 1))) + 1
   if !_reserve(need) {
      queue_rect(0.0, 0.0, sw, sh, color_b)
      mut row = start_row
      while row <= end_row {
         def y0, y1 = math.floor(float(row) * cell - world_top), math.floor(float(row + 1) * cell - world_top)
         mut col = start_col
         while col <= end_col {
            if (row + col) % 2 == 0 {
               def x0, x1 = math.floor(float(col) * cell - world_left), math.floor(float(col + 1) * cell - world_left)
               queue_rect(x0, y0, x1 - x0, y1 - y0, color_a)
            }
            col += 1
         }
         row += 1
      }
      return flush()
   }
   _count = 0
   _write(_count, 0.0, 0.0, sw, sh, color_b)
   _count += 1
   mut row = start_row
   while row <= end_row {
      def y0, y1 = math.floor(float(row) * cell - world_top), math.floor(float(row + 1) * cell - world_top)
      mut col = start_col
      while col <= end_col {
         if (row + col) % 2 == 0 {
            def x0, x1 = math.floor(float(col) * cell - world_left), math.floor(float(col + 1) * cell - world_left)
            _write(_count, x0, y0, x1 - x0, y1 - y0, color_a)
            _count += 1
         }
         col += 1
      }
      row += 1
   }
   flush()
}

@inline
fn _put_vertex(ptr p, int n, f64 x, f64 y, f64 u, f64 v, int color, int tex) int {
   def o = p + n * VERTEX_STRIDE
   ;; Keep the whole renderer vertex64 layout initialized. Leaving z/normal/uv2
   ;; uninitialized makes rotated static sprites randomly clip or sample like a
   ;; missing transparent texture on GL/VK, because static VBO uploads preserve
   ;; the garbage bytes from malloc.
   store32_f32(o, x, 0)
   store32_f32(o, y, 4)
   store32_f32(o, 0.0, 8)
   store32_f32(o, u, 12)
   store32_f32(o, v, 16)
   store32(o, color, 20)
   store32_f32(o, 0.0, 24)
   store32_f32(o, 0.0, 28)
   store32_f32(o, 1.0, 32)
   store32_f32(o, 1.0, 36)
   store32_f32(o, 0.0, 40)
   store32_f32(o, 0.0, 44)
   store32_f32(o, 1.0, 48)
   store32_f32(o, 0.0, 52)
   store32_f32(o, 0.0, 56)
   store32(o, tex, 60)
   0
}

@inline
fn _put_quad(ptr p, int n, f64 x, f64 y, f64 w, f64 h, int color) int {
   _put_vertex(p, n, x, y, 0.0, 0.0, color, 0)
   _put_vertex(p, n + 1, x, y + h, 0.0, 1.0, color, 0)
   _put_vertex(p, n + 2, x + w, y + h, 1.0, 1.0, color, 0)
   _put_vertex(p, n + 3, x + w, y + h, 1.0, 1.0, color, 0)
   _put_vertex(p, n + 4, x + w, y, 1.0, 0.0, color, 0)
   _put_vertex(p, n + 5, x, y, 0.0, 0.0, color, 0)
   n + 6
}

fn release_static_checker(list cache) int {
   "Releases the buffers returned by `static_checker`."
   def sbuf = cache.get(0, 0)
   if is_dict(sbuf) { gfx.mesh_destroy(sbuf) }
   if cache.get(6, 0) { free(cache.get(6, 0)) }
   0
}

fn _static_checker_dynamic(
   ptr buf,
   int cap,
   int start_col,
   int start_row,
   int end_col,
   int end_row,
   f64 cell,
   int color
) int {
   mut n = 0
   mut row = start_row
   while row <= end_row && n < cap {
      mut col = start_col
      while col <= end_col && n < cap {
         if (row + col) % 2 == 0 {
            def rec = buf + n * RECT_STRIDE
            store32_f32(rec, float(col) * cell, 0)
            store32_f32(rec, float(row) * cell, 4)
            store32_f32(rec, cell, 8)
            store32_f32(rec, cell, 12)
            store32(rec, color, 16)
            n += 1
         }
         col += 1
      }
      row += 1
   }
   n
}

fn static_checker(list cache, f64 world_left, f64 world_top, f64 sw, f64 sh, f64 cell, int color_a) list {
   "Draws a camera-aligned checkerboard through a cached static GPU mesh."
   if sw <= 0.0 || sh <= 0.0 || cell <= 0.0 { return cache }
   def start_col, start_row = int(math.floor(world_left / cell)) - 1, int(math.floor(world_top / cell)) - 1
   def end_col = int(math.floor((world_left + sw) / cell)) + 2
   def end_row = int(math.floor((world_top + sh) / cell)) + 2
   def changed = start_col != int(cache.get(1, 0)) ||
   start_row != int(cache.get(2, 0)) ||
   end_col != int(cache.get(3, 0)) ||
   end_row != int(cache.get(4, 0))
   mut sbuf = cache.get(0, 0)
   mut count = int(cache.get(5, 0))
   mut buf = cache.get(6, 0)
   mut cap = int(cache.get(7, 0))
   mut mode = int(cache.get(8, 0))
   def need = int(math.max(2, (end_col - start_col + 1) * (end_row - start_row + 1)))
   if changed || mode == 0 {
      if is_dict(sbuf) { gfx.mesh_destroy(sbuf) }
      sbuf = 0
      count = 0
      def verts = malloc(need * 6 * VERTEX_STRIDE)
      if verts {
         mut row = start_row
         while row <= end_row {
            mut col = start_col
            while col <= end_col {
               if (row + col) % 2 == 0 {
                  count = _put_quad(verts, count, float(col) * cell, float(row) * cell, cell, cell, color_a)
               }
               col += 1
            }
            row += 1
         }
         mut opts = dict(4)
         opts["unlit"] = true
         opts["vc_mode"] = 1
         opts["no_cull"] = true
         sbuf = gfx.mesh_create_static(verts, count, false, opts)
         if !is_dict(sbuf) { free(verts) }
      }
      if is_dict(sbuf) {
         mode = 1
      } else {
         mode = 2
         if need > cap {
            def next_buf = malloc(need * RECT_STRIDE)
            if next_buf {
               if buf { free(buf) }
               buf = next_buf
               cap = need
            }
         }
         count = buf && cap >= need ? _static_checker_dynamic(buf, cap, start_col, start_row, end_col, end_row, cell, color_a) : 0
      }
   }
   gfx.set_ortho_2d(world_left, world_left + sw, world_top, world_top + sh)
   if mode == 1 && is_dict(sbuf) {
      gfx.set_unlit(true)
      gfx.draw_mesh(sbuf, false, 1.0)
   } elif buf && count > 0 {
      gfx.draw_rects_fast_ptr(buf, count, RECT_STRIDE)
   }
   [sbuf, start_col, start_row, end_col, end_row, count, buf, cap, mode]
}

fn rgba_mesh(any data, int w, int h, int channels=4, f64 scale=1.0, int alpha_min=1) dict {
   "Builds a static colored-quad mesh from raw RGBA/RGB image pixels."
   if !data || w <= 0 || h <= 0 || channels <= 0 || scale <= 0.0 { return {} }
   mut visible = 0
   mut p = 0
   def pixels = w * h
   while p < pixels {
      def a = channels > 3 ? load8(data, p * channels + 3) : 255
      if a >= alpha_min { visible += 1 }
      p += 1
   }
   if visible <= 0 { return {} }
   def verts = malloc(visible * 6 * VERTEX_STRIDE)
   if !verts { return {} }
   mut n = 0
   mut y = 0
   while y < h {
      mut x = 0
      while x < w {
         def si = (y * w + x) * channels
         def a = channels > 3 ? load8(data, si + 3) : 255
         if a >= alpha_min {
            def r = load8(data, si)
            def g = channels > 1 ? load8(data, si + 1) : r
            def b = channels > 2 ? load8(data, si + 2) : r
            def color = gfx.color_pack(float(r) / 255.0, float(g) / 255.0, float(b) / 255.0, float(a) / 255.0)
            n = _put_quad(
               verts,
               n,
               (float(x) - float(w) * 0.5) * scale,
               (float(y) - float(h) * 0.5) * scale,
               scale,
               scale,
               color
            )
         }
         x += 1
      }
      y += 1
   }
   mut opts = dict(4)
   opts["unlit"] = true
   opts["vc_mode"] = 1
   opts["no_cull"] = true
   def sbuf = gfx.mesh_create_static(verts, n, false, opts)
   if !is_dict(sbuf) { free(verts) }
   is_dict(sbuf) ? {"mesh": sbuf, "count": n, "w": w, "h": h, "scale": scale} : {}
}

fn release_mesh(any mesh) int {
   "Releases a mesh returned by `rgba_mesh`."
   if is_dict(mesh) {
      def sbuf = mesh.get("mesh", 0)
      if is_dict(sbuf) { gfx.mesh_destroy(sbuf) }
   }
   0
}

fn draw_mesh(dict mesh, f64 cx, f64 cy, f64 rot_deg=0.0, bool flip_x=false) bool {
   "Draws a static colored mesh around `cx,cy` with optional rotation and X flip."
   def sbuf = mesh.get("mesh", 0)
   def count = int(mesh.get("count", 0))
   if !is_dict(sbuf) || count <= 0 { return false }
   rmat.mat4_translate_into(cx, cy, 0.0, _mesh_t)
   rmat.mat4_rotate_z_into(rot_deg * DEG_TO_RAD, _mesh_r)
   rmat.mat4_scale_into(flip_x ? -1.0 : 1.0, 1.0, 1.0, _mesh_s)
   rmat.mat4_mul_into(_mesh_r, _mesh_s, _mesh_tmp)
   rmat.mat4_mul_into(_mesh_t, _mesh_tmp, _mesh_model)
   gfx.set_model_matrix(_mesh_model)
   gfx.set_unlit(true)
   def ok = gfx.draw_mesh(sbuf, false, 1.0)
   gfx.set_model_matrix(_mesh_ident)
   ok
}

@jit
fn draw_tex_uv(
   f64 x, f64 y, f64 w, f64 h, int tex_id,
   f64 u1, f64 v1, f64 u2, f64 v2,
   f64 r=1.0, f64 g=1.0, f64 b=1.0, f64 a=1.0
) bool {
   "Queues a textured rectangle. Solids and textures are flushed together before text."
   if w <= 0.0 || h <= 0.0 { return true }
   if _tri_count > 0 { _flush_tris() }
   if _line_buf_count > 0 { _flush_lines() }
   if !_reserve_tex(_tex_count + 1) {
      if _packet_recording { return false }
      flush()
      gfx.draw_rect_tex_uv(x, y, w, h, tex_id, u1, v1, u2, v2, r, g, b, a)
      return true
   }
   _write_tex(_tex_count, x, y, w, h, tex_id, u1, v1, u2, v2, r, g, b, a)
   _tex_count += 1
   if !_packet_recording && _tex_count >= RECT_SOFT_FLUSH { flush() }
   true
}
