;; File-backed software virtual texture residency. Physical pages contain
;; 128x128 texels plus a one-texel gutter; the coarse 128..1 mip tail is
;; always resident. The renderer thread owns the cache and its GPU resources.
module core.os.render.viewer.graphics.texture.virtual(pack, bake, open, open_runtime, close, attach, begin_requests, request, request_region, demand_region, commit_demands, stream, resident_slot, stats, draw, tile_edge, tile_pitch, tile_bytes, queue_capacity)
use core
use core.mem
use core.math
use core.os (file_read, file_remove)
use core.os.path as path
use core.os.sys as sys
use core.os.render as gfx
use core.os.render.viewer.graphics.texture as tex
use core.os.render.backend.vk as vk
use core.os.render.backend.vk.state as vk_state
use core.os.render.backend.vk.texture as vk_tex
use core.os.render.backend.vk.vulkan as vulkan
use core.os.render.viewer.graphics.texture.virtual.registry as registry
use core.os.render.viewer.graphics.texture.virtual.runtime as runtime_bake
use core.math.parse.data.json (json_try_decode_bounded)

def tile_edge = 128
def tile_pitch = 130
def tile_bytes = tile_pitch * tile_pitch * 4
def queue_capacity = 256
def header_bytes = 16
def magic = 0x3154564e ;; NVT1
def tail_bytes = 87380 ;; packed RGBA8 mip chain from 128x128 through 1x1

fn _supported() bool {
   #linux {
      #if x86_64 || aarch64 { return true } #endif
   } #endif
   false
}

fn _valid(int size, int format) bool {
   size >= 256 && size <= 16384 && (size & (size - 1)) == 0 &&
   (format == 37 || format == 43)
}

fn _page_count(int grid) int {
   mut total = 0
   mut n = grid
   while n > 1 { total += n * n n = n >> 1 }
   total
}

fn _tail_mip(int grid) int {
   mut level = 0
   mut n = grid
   while n > 1 { level += 1 n = n >> 1 }
   level
}

fn _read_at(int fd, ptr dst, int bytes, int offset) bool {
   mut number = 17
   #aarch64 { number = 67 } #endif
   mut done = 0
   while done < bytes {
      def n = sys.syscall(number, fd, dst + done, bytes - done, offset + done)
      if n == -4 { continue }
      if n <= 0 { return false }
      done += n
   }
   true
}

fn _write(int fd, ptr src, int bytes) bool {
   mut done = 0
   while done < bytes {
      def n = __write_fd_raw(fd, src + done, bytes - done)
      if n == -4 { continue }
      if n <= 0 { return false }
      done += n
   }
   true
}

fn _file_size(int fd) int {
   mut number = 332
   #aarch64 { number = 291 } #endif
   def ptr info = malloc(256)
   if !info { return -1 }
   defer { free(info) }
   if sys.syscall(number, fd, "", 4096, 513, info) != 0 ||
   (load32(info, 0) & 513) != 513 || (load16(info, 28) & 61440) != 32768 { return -1 }
   load64_i(info, 40)
}

fn _extract(ptr dst, ptr mip, int dim, int x, int y) {
   ;; Include real neighbouring texels (clamp only at the texture boundary).
   ;; A bilinear tap never crosses into another physical slot.
   for row in range(tile_pitch) {
      def sy = clamp(y * tile_edge + row - 1, 0, dim - 1)
      def ptr src = mip + (sy * dim + x * tile_edge) * 4
      def ptr out = dst + row * tile_pitch * 4
      memcpy(out + 4, src, tile_edge * 4)
      store32(out, load32(src, x > 0 ? -4 : 0), 0)
      store32(out, load32(src, (x + 1) * tile_edge < dim ? tile_edge * 4 : (tile_edge - 1) * 4), (tile_pitch - 1) * 4)
   }
}

fn _write_header(int fd, ptr scratch, int size, int format) bool {
   store32(scratch, magic, 0)
   store32(scratch, size, 4)
   store32(scratch, format, 8)
   store32(scratch, tile_pitch, 12)
   _write(fd, scratch, header_bytes)
}

fn _write_level(int fd, ptr scratch, ptr level, int dim) bool {
   if dim <= tile_edge { return _write(fd, level, dim * dim * 4) }
   def grid = dim / tile_edge
   for y in range(grid) {
      for x in range(grid) {
         _extract(scratch, level, dim, x, y)
         if !_write(fd, scratch, tile_bytes) { return false }
      }
   }
   true
}

fn pack(str file, int size, int format, ptr mips, int bytes) bool {
   "Bake a caller-owned, correctly filtered packed RGBA mip chain to a new NVT1 file. Color chains must be filtered in linear light and stored as sRGB; data chains are linear."
   if !_supported() || !_valid(size, format) || !mips || bytes != tex.rgba_mip_total_bytes(size, size) { return false }
   def ptr scratch = malloc(tile_bytes)
   if !scratch { return false }
   defer { free(scratch) }
   ;; Never overwrite an authored file. Runtime readers pin the immutable
   ;; backing file, and stream a contiguous record per requested tile.
   def int fd = __open_raw(file, 0xA08C1, 384)
   if fd < 0 { return false }
   mut bool success = false
   defer { sys.sys_close_quiet(fd) if !success { _ = file_remove(file) } }
   if !_write_header(fd, scratch, size, format) { return false }
   mut dim = size
   mut off = 0
   while dim > tile_edge {
      if !_write_level(fd, scratch, mips + off, dim) { return false }
      off += dim * dim * 4
      dim = dim >> 1
   }
   success = _write(fd, mips + off, tail_bytes)
   success
}

fn _downsample(ptr dst, ptr src, int dim, ptr srgb_lut) {
   ;; Forward writes are safe in-place: each destination texel is at or
   ;; before the first source texel of its 2x2 footprint.
   def next = dim / 2
   for y in range(next) {
      for x in range(next) {
         def a = (2 * y * dim + 2 * x) * 4
         def b = a + dim * 4
         def out = (y * next + x) * 4
         for c in range(4) {
            def r0 = load8(src, a + c)
            def r1 = load8(src, a + 4 + c)
            def r2 = load8(src, b + c)
            def r3 = load8(src, b + 4 + c)
            mut value = 0
            if srgb_lut && c < 3 {
               def f64 avg = (float(load64_f64(srgb_lut, r0 * 8)) + float(load64_f64(srgb_lut, r1 * 8)) +
                  float(load64_f64(srgb_lut, r2 * 8)) + float(load64_f64(srgb_lut, r3 * 8))) * 0.25
               value = tex.linear_to_srgb_u8(avg)
            } else { value = (r0 + r1 + r2 + r3 + 2) / 4 }
            store8(dst, value, out + c)
         }
      }
   }
}

fn bake(str file, int size, int format, ptr rgba, int bytes) bool {
   "Bake a base RGBA image with correctly filtered mip levels. sRGB RGB channels are averaged in linear light, alpha and linear data channels are averaged directly."
   if !_supported() || !_valid(size, format) || !rgba || bytes != size * size * 4 { return false }
   ;; The offline baker borrows the base image and needs only the largest
   ;; lower mip, not a second full chain. All later mips reuse that buffer.
   def ptr scratch = malloc(tile_bytes)
   def ptr mip = malloc(bytes / 4)
   def ptr lut = malloc(256 * 8)
   defer { free(scratch) free(mip) free(lut) }
   if !scratch || !mip || !lut { return false }
   mut ptr color = 0
   if format == 43 {
      for i in range(256) { store64_f64(lut, tex.srgb_to_linear_chan(float(i) / 255.0), i * 8) }
      color = lut
   }
   def int fd = __open_raw(file, 0xA08C1, 384)
   if fd < 0 { return false }
   mut bool success = false
   defer { sys.sys_close_quiet(fd) if !success { _ = file_remove(file) } }
   if !_write_header(fd, scratch, size, format) { return false }
   mut int dim = size
   mut ptr current = rgba
   while true {
      if !_write_level(fd, scratch, current, dim) { return false }
      if dim == 1 { break }
      _downsample(mip, current, dim, color)
      current = mip
      dim = dim >> 1
   }
   success = true
   true
}

fn open(str file, int side=4) dict {
   "Open an immutable tile source. side^2 is the physical slot budget (1..64); no full-resolution image is loaded."
   if !_supported() || side < 1 || side > 8 { return {} }
   def int fd = __open_raw(file, 0xA0800, 0)
   if fd < 0 { return {} }
   def ptr h = malloc(header_bytes)
   if !h { sys.sys_close_quiet(fd) return {} }
   defer { free(h) }
   if !_read_at(fd, h, header_bytes, 0) || load32(h, 0) != magic || load32(h, 12) != tile_pitch {
      sys.sys_close_quiet(fd) return {}
   }
   def size = load32(h, 4)
   def format = load32(h, 8)
   if !_valid(size, format) { sys.sys_close_quiet(fd) return {} }
   def grid = size / tile_edge
   def pages = _page_count(grid)
   def tail_offset = header_bytes + pages * tile_bytes
   if _file_size(fd) != tail_offset + tail_bytes { sys.sys_close_quiet(fd) return {} }
   def s = _allocate(size,format,side,fd)
   if s.len == 0 { sys.sys_close_quiet(fd) }
   s
}

fn open_runtime(str file, int side=4) dict {
   "Open a bounded RVT1 JSON recipe instead of pre-baked pages. A malformed recipe can fall back to NVT or the original image."
   if !_supported() || side < 1 || side > 8 { return {} }
   def int fd = __open_raw(file, 0xA0800, 0)
   if fd < 0 { return {} }
   defer { sys.sys_close_quiet(fd) }
   def len = _file_size(fd)
   if len <= 0 || len > 4096 { return {} }
   def any data = bytes_new_raw(len+1)
   if !data || !_read_at(fd,data,len,0) { return {} }
   store8(data,0,len)
   def parsed = json_try_decode_bounded(init_str(data,len),4)
   if !parsed.get("ok",false) { return {} }
   def r = runtime_bake.recipe(parsed.get("value",0))
   if r.len == 0 { return {} }
   def s = _allocate(int(r.get("size")),43,side,-1)
   if s.len > 0 { s["recipe"] = r }
   s
}

fn _allocate(int size, int format, int side, int fd) dict {
   def grid = size / tile_edge
   def pages = _page_count(grid)
   def tail_offset = header_bytes + pages * tile_bytes
   ;; Row zero contains the material shader's atlas/tail IDs and geometry.
   ;; Logical page addresses start at row one.
   def table_h = 1 + (pages + grid - 1) / grid
   def table_bytes = grid * table_h * 4
   def slots = side * side
   ;; Preallocate table, queue membership, queue, slot ownership, age,
   ;; tile staging, and push constants. Requests and streaming do not grow
   ;; the working set, even when the source has tens of thousands of pages.
   def pending_off = table_bytes
   def queue_off = (pending_off + pages + 7) & ~7
   def owners_off = queue_off + queue_capacity * 4
   def ages_off = (owners_off + slots * 4 + 7) & ~7
   def demand_off = ages_off + slots * 8
   def rank_off = demand_off + pages * 4
   def tile_off = rank_off + slots * 8
   def pc_off = tile_off + tile_bytes
   def ptr slab = zalloc(pc_off + 48)
   if !slab { return {} }
   {"fd":fd, "size":size, "format":format, "grid":grid, "pages":pages,
      "tail_mip":_tail_mip(grid), "tail_offset":tail_offset,
      "table_h":table_h, "table_bytes":table_bytes, "side":side, "slots":slots,
      "slab":slab, "slab_bytes":pc_off + 48, "table_base":slab, "table":slab + grid * 4,
      "pending":slab + pending_off, "queue":slab + queue_off,
      "owners":slab + owners_off, "ages":slab + ages_off, "demand":slab+demand_off,"rank":slab+rank_off,"tile":slab + tile_off, "pc":slab + pc_off,
      "head":0, "queued":0, "clock":0, "resident":0, "uploads":0, "evictions":0, "read_errors":0,
      "atlas":-1, "indirection":-1, "tail":-1, "pipeline":0, "backend":-1, "attached":false, "live":false, "material":false,
      "recipe":0,"baked":0,"selected":0}
}

fn _id(dict s, int mip, int x, int y) int {
   if !s.get("slab") || mip < 0 || mip >= int(s.get("tail_mip")) { return -1 }
   mut grid = int(s.get("grid"))
   mut index = 0
   for i in range(mip) { index += grid * grid grid = grid >> 1 }
   if x < 0 || y < 0 || x >= grid || y >= grid { return -1 }
   index + y * grid + x
}

fn _slot(dict s, int page) int {
   def ptr table = s.get("table")
   if page < 0 || page >= int(s.get("pages")) || load8(table, page * 4 + 3) == 0 { return -1 }
   load8(table, page * 4) + load8(table, page * 4 + 1) * int(s.get("side"))
}

fn resident_slot(dict s, int mip, int x, int y) int { _slot(s, _id(s, mip, x, y)) }

fn _touch(dict s, int slot) {
   def now = int(s.get("clock")) + 1
   s["clock"] = now
   store64(s.get("ages"), now, slot * 8)
}

fn request(dict s, int mip, int x, int y) bool {
   def page = _id(s, mip, x, y)
   if page < 0 { return false }
   def slot = _slot(s, page)
   if slot >= 0 { _touch(s, slot) return true }
   def ptr pending = s.get("pending")
   if load8(pending, page) != 0 { return true }
   def n = int(s.get("queued"))
   if n >= queue_capacity { return false }
   store32(s.get("queue"), page, ((int(s.get("head")) + n) % queue_capacity) * 4)
   store8(pending, 1, page)
   s["queued"] = n + 1
   true
}

fn begin_requests(dict s) {
   "Discard pending requests when the projected view changes; retain resident pages and their ages."
   if !s.get("slab") { return }
   memset(s.get("pending"), 0, int(s.get("pages")))
   memset(s.get("demand"), 0, int(s.get("pages"))*4)
   s["head"] = 0
   s["queued"] = 0
   s["selected"] = 0
}

fn request_region(dict s, f64 u0, f64 v0, f64 u1, f64 v1, f64 screen_w, f64 screen_h, int max_pending=queue_capacity) int {
   "Queue pages intersecting a projected texture rectangle. Coarser level first, then finer level, using the same footprint rule as the shader."
   if !s.get("slab") || !(u1 > u0 && v1 > v0 && screen_w > 0.0 && screen_h > 0.0) { return 0 }
   def size = float(s.get("size"))
   def footprint = max((u1 - u0) * size / screen_w, (v1 - v0) * size / screen_h)
   def int mip = int(clamp(int(floor(log2(max(1.0, footprint)))), 0, int(s.get("tail_mip"))))
   def int coarser = int(min(mip + 1, int(s.get("tail_mip")) - 1))
   mut int level = coarser
   mut int accepted = 0
   while level >= mip {
      def grid = int(s.get("grid")) >> level
      def int x0 = int(clamp(int(floor(u0 * float(grid))), 0, grid - 1))
      def int y0 = int(clamp(int(floor(v0 * float(grid))), 0, grid - 1))
      def int x1 = int(clamp(int(ceil(u1 * float(grid))) - 1, 0, grid - 1))
      def int y1 = int(clamp(int(ceil(v1 * float(grid))) - 1, 0, grid - 1))
      mut int y = y0
      while y <= y1 {
         mut int x = x0
         while x <= x1 {
            if int(s.get("queued")) >= max_pending { return accepted }
            if !request(s, level, x, y) { return accepted }
            accepted += 1
            x += 1
         }
         y += 1
      }
      level -= 1
   }
   accepted
}

fn _region_count(int grid, f64 u0, f64 v0, f64 u1, f64 v1) int {
   def int x0 = int(clamp(int(floor(u0*grid)),0,grid-1))
   def int y0 = int(clamp(int(floor(v0*grid)),0,grid-1))
   def int x1 = int(clamp(int(ceil(u1*grid))-1,0,grid-1))
   def int y1 = int(clamp(int(ceil(v1*grid))-1,0,grid-1))
   (x1-x0+1)*(y1-y0+1)
}

fn demand_region(dict s, f64 u0, f64 v0, f64 u1, f64 v1, f64 footprint, f64 screen_area) int {
   "Accumulate visible screen-pixel demand, coarse coverage first. Broad requests coarsen to a bounded candidate footprint instead of privileging the upper-left tiles."
   if !s.get("slab") || !(u1>u0 && v1>v0 && u0>=0.0 && v0>=0.0 && u1<=1.0 && v1<=1.0 &&
      footprint>0.0 && footprint<1e30 && screen_area>0.0 && screen_area<1e30) { return 0 }
   def tail = int(s.get("tail_mip"))
   def base_grid = int(s.get("grid"))
   def slots = int(s.get("slots"))
   mut mip = int(clamp(int(floor(log2(max(1.0,footprint)))),0,tail))
   while mip < tail && _region_count(base_grid>>mip,u0,v0,u1,v1)>slots { mip += 1 }
   if mip >= tail { return 0 }
   mut level = min(mip+1,tail-1)
   mut count = 0
   def ptr scores = s.get("demand")
   def f64 area_uv = (u1-u0)*(v1-v0)
   while level >= mip {
      def grid = base_grid>>level
      def f64 inv = 1.0/float(grid)
      def int x0 = int(clamp(int(floor(u0*grid)),0,grid-1))
      def int y0 = int(clamp(int(floor(v0*grid)),0,grid-1))
      def int x1 = int(clamp(int(ceil(u1*grid))-1,0,grid-1))
      def int y1 = int(clamp(int(ceil(v1*grid))-1,0,grid-1))
      for y in range(y0,y1+1) {
         for x in range(x0,x1+1) {
            def f64 du = max(0.0,min(u1,float(x+1)*inv)-max(u0,float(x)*inv))
            def f64 dv = max(0.0,min(v1,float(y+1)*inv)-max(v0,float(y)*inv))
            ;; Parent pages cover more pixels and guarantee a useful fallback
            ;; even when the working set cannot contain every fine page.
            def f64 weight = level>mip ? 2.0 : 1.0
            def int score = int(clamp(screen_area*du*dv/area_uv*weight*16.0,1.0,100000000.0))
            def page = _id(s,level,x,y)
            store32(scores,min(1000000000,load32(scores,page*4)+score),page*4)
            count += 1
         }
      }
      level -= 1
   }
   count
}

fn commit_demands(dict s) int {
   "Select a globally ranked set no larger than physical residency. Touch every selected resident before queuing misses, so new requests cannot evict useful pages."
   if !s.get("slab") || int(s.get("queued")) != 0 { return 0 }
   def slots = int(s.get("slots"))
   def ptr rank = s.get("rank")
   def ptr demand = s.get("demand")
   mut n = 0
   for page in range(int(s.get("pages"))) {
      mut score = load32(demand,page*4)
      if score <= 0 { continue }
      ;; Modest hysteresis: an already resident page wins near-equal demand.
      if _slot(s,page)>=0 { score += score/8 }
      if n == slots && score <= load32(rank,(n-1)*8+4) { continue }
      mut at = min(n,slots-1)
      while at>0 && score>load32(rank,(at-1)*8+4) {
         store32(rank,load32(rank,(at-1)*8),at*8)
         store32(rank,load32(rank,(at-1)*8+4),at*8+4)
         at -= 1
      }
      store32(rank,page,at*8)
      store32(rank,score,at*8+4)
      n = min(n+1,slots)
   }
   s["selected"] = n
   s["head"] = 0
   for i in range(n) {
      def slot = _slot(s,load32(rank,i*8))
      if slot>=0 { _touch(s,slot) }
   }
   for i in range(n) {
      def page = load32(rank,i*8)
      if _slot(s,page)>=0 { continue }
      def q = int(s.get("queued"))
      store32(s.get("queue"),page,q*4)
      store8(s.get("pending"),1,page)
      s["queued"] = q+1
   }
   int(s.get("queued"))
}

fn _victim(dict s) int {
   def ptr owners = s.get("owners")
   def ptr ages = s.get("ages")
   mut oldest = 0
   mut age = load64_i(ages, 0)
   for slot in range(int(s.get("slots"))) {
      if load32(owners, slot * 4) == 0 { return slot }
      def t = load64_i(ages, slot * 8)
      if t < age { oldest = slot age = t }
   }
   oldest
}

fn _pop(dict s) int {
   def head = int(s.get("head"))
   def page = load32(s.get("queue"), head * 4)
   store8(s.get("pending"), 0, page)
   s["head"] = (head + 1) % queue_capacity
   s["queued"] = int(s.get("queued")) - 1
   page
}

fn _publish(dict s, int page, int slot) {
   def ptr owners = s.get("owners")
   def ptr table = s.get("table")
   def old = load32(owners, slot * 4)
   if old != 0 {
      store32(table, 0, (old - 1) * 4)
      s["evictions"] = int(s.get("evictions")) + 1
   } else { s["resident"] = int(s.get("resident")) + 1 }
   def side = int(s.get("side"))
   store32(table, 0xff000000 | ((slot / side) << 8) | (slot % side), page * 4)
   store32(owners, page + 1, slot * 4)
   _touch(s, slot)
}

fn _load_page(dict s, int page, ptr tile) bool {
   if !is_dict(s.get("recipe",0)) { return _read_at(int(s.get("fd")),tile,tile_bytes,header_bytes+page*tile_bytes) }
   mut grid = int(s.get("grid"))
   mut index = page
   while grid>1 && index>=grid*grid { index -= grid*grid grid = grid>>1 }
   if grid<=1 { return false }
   runtime_bake.bake_region(s.get("recipe"),tile,grid*tile_edge,(index%grid)*tile_edge-1,(index/grid)*tile_edge-1,tile_pitch,tile_pitch)
}

fn _load_tail(dict s, ptr tail) bool {
   if !is_dict(s.get("recipe",0)) { return _read_at(int(s.get("fd")),tail,tail_bytes,int(s.get("tail_offset"))) }
   mut dim = tile_edge
   mut off = 0
   while dim>=1 {
      if !runtime_bake.bake_region(s.get("recipe"),tail+off,dim,0,0,dim,dim) { return false }
      off += dim*dim*4
      dim = dim>>1
   }
   true
}

fn stream(dict s, int budget=2) int {
   "Before a frame, load at most budget pages (hard cap 16) and publish their indirection once tile uploads succeed. A failed read retains the old resident page."
   if !s.get("slab") || budget <= 0 || int(s.get("queued")) == 0 { return 0 }
   if s.get("attached") && !s.get("live") { return 0 }
   def live = s.get("live")
   if live && (vk_state.frame_open() || !vk.wait_idle()) { return 0 }
   def ptr tile = s.get("tile")
   def side = int(s.get("side"))
   mut attempts = 0
   mut loaded = 0
   def int limit = int(min(budget, 16))
   while attempts < limit && int(s.get("queued")) > 0 {
      def page = _pop(s)
      attempts += 1
      if !_load_page(s,page,tile) {
         s["read_errors"] = int(s.get("read_errors")) + 1
         continue
      }
      if is_dict(s.get("recipe",0)) { s["baked"] = int(s.get("baked"))+1 }
      def slot = _victim(s)
      if live && !vk.update_texture_rect(int(s.get("atlas")), (slot % side) * tile_pitch, (slot / side) * tile_pitch, tile_pitch, tile_pitch, tile) {
         ;; A partially uploaded physical slot cannot be exposed through an
         ;; old or a new mapping. Fall back to the independent mip tail.
         s["live"] = false
         if s.get("material") { registry.unregister(int(s.get("tail"))) }
         return loaded
      }
      _publish(s, page, slot)
      s["uploads"] = int(s.get("uploads")) + 1
      loaded += 1
   }
   if live && loaded > 0 && !vk.update_texture_rect(int(s.get("indirection")), 0, 0, int(s.get("grid")), int(s.get("table_h")), s.get("table_base")) {
      s["live"] = false
      if s.get("material") { registry.unregister(int(s.get("tail"))) }
   }
   loaded
}

fn _shader(str name) str {
   def file = path.resolve_repo_asset("etc/assets/shaders/" + name)
   def r = file_read(file)
   is_ok(r) ? unwrap(r) : ""
}

fn _pipeline() any {
   def vs = _shader("sdf.vert.glsl")
   def fs = _shader("virtual.frag.glsl")
   if vs == "" || fs == "" { return 0 }
   def vert = vk.create_shader_module_from_source(vs, "vert")
   if !vert { return 0 }
   defer { vulkan.destroy_shader_module(vk._get_device(), vert, 0) }
   def frag = vk.create_shader_module_from_source(fs, "frag")
   if !frag { return 0 }
   defer { vulkan.destroy_shader_module(vk._get_device(), frag, 0) }
   vk.create_pipeline(vert, frag, 3, 0, 0, 0)
}

fn _drop_atlas(dict s) {
   if s.get("material") { registry.unregister(int(s.get("tail"))) }
   if s.get("pipeline") { vulkan.destroy_pipeline(vk._get_device(), s.get("pipeline"), 0) }
   s["pipeline"] = 0
   for name in ["atlas", "indirection"] {
      def id = int(s.get(name))
      if id > 0 {
         _ = vk_tex.set_texture_protected(id, false)
         _ = gfx.texture_destroy(id)
      }
      s[name] = -1
   }
   s["live"] = false
}

fn attach(dict s, bool virtual=true, bool material=false) bool {
   "Create the resident conventional mip tail; enable virtual sampling on native Vulkan when the atlas, page table and shader are available."
   if !s.get("slab") || s.get("attached") || int(s.get("resident")) != 0 { return false }
   def backend = gfx.get_active_backend()
   if backend != gfx.BACKEND_VK && backend != gfx.BACKEND_GL { return false }
   if backend == gfx.BACKEND_VK && vk_state.frame_open() { return false }
   def ptr tail = malloc(tail_bytes)
   if !tail { return false }
   defer { free(tail) }
   if !_load_tail(s,tail) { return false }
   def format = int(s.get("format"))
   def tail_id = backend == gfx.BACKEND_VK ?
   vk.create_texture_ex(tile_edge, tile_edge, tail, format, 1, 33071, 33071, true, tail_bytes) :
   gfx.texture_create_rgba(tile_edge, tile_edge, tail, format, 1, 33071, 33071, true)
   if tail_id <= 0 { return false }
   s["attached"] = true
   s["backend"] = backend
   s["tail"] = tail_id
   if backend != gfx.BACKEND_VK { return true }
   _ = vk_tex.set_texture_protected(tail_id, true)
   if !virtual || !vk_state._bindless_enabled || !vk_state._bindless_ds { return true }
   def edge = int(s.get("side")) * tile_pitch
   def ptr empty = zalloc(edge * edge * 4)
   if !empty { return true }
   def atlas = vk.create_texture_ex(edge, edge, empty, format, 1, 33071, 33071, false)
   free(empty)
   if atlas <= 0 { return true }
   s["atlas"] = atlas
   _ = vk_tex.set_texture_protected(atlas, true)
   def ptr meta = s.get("table_base")
   store16(meta, atlas, 0)
   store16(meta, tail_id, 2)
   store8(meta, int(s.get("grid")), 4)
   store8(meta, int(s.get("tail_mip")), 5)
   store8(meta, int(s.get("side")), 6)
   def table = vk.create_texture_ex(int(s.get("grid")), int(s.get("table_h")), meta, 37, 0, 33071, 33071, false)
   if table <= 0 { _drop_atlas(s) return true }
   s["indirection"] = table
   _ = vk_tex.set_texture_protected(table, true)
   if material {
      if atlas >= 1024 || !registry.register(tail_id, table) { _drop_atlas(s) return true }
      s["material"] = true
      s["live"] = true
      return true
   }
   def pipe = _pipeline()
   if !pipe { _drop_atlas(s) return true }
   s["pipeline"] = pipe
   s["live"] = true
   true
}

fn draw(dict s, f64 x, f64 y, f64 w, f64 h, f64 u0=0.0, f64 v0=0.0, f64 u1=1.0, f64 v1=1.0) bool {
   if !s.get("attached") || w <= 0.0 || h <= 0.0 || !(u1 > u0 && v1 > v0) { return false }
   if gfx.get_active_backend() != s.get("backend") { return false }
   if s.get("live") && !s.get("material") {
      def ptr pc = s.get("pc")
      store32_f32(pc, u0, 0) store32_f32(pc, v0, 4)
      store32_f32(pc, u1, 8) store32_f32(pc, v1, 12)
      store32(pc, int(s.get("atlas")), 16) store32(pc, int(s.get("indirection")), 20)
      store32(pc, int(s.get("tail")), 24) store32(pc, int(s.get("size")), 28)
      store32(pc, int(s.get("grid")), 32) store32(pc, int(s.get("tail_mip")), 36)
      store32(pc, int(s.get("side")), 40) store32(pc, s.get("format") == 43 ? 1 : 0, 44)
      if gfx.draw_shader_rect(x, y, w, h, s.get("pipeline"), pc, 48, 128) { return true }
   }
   gfx.draw_rect_tex_uv(x, y, w, h, int(s.get("tail")), u0, v0, u1, v1, 1.0, 1.0, 1.0, 1.0)
}

fn stats(dict s) dict {
   if !s.get("slab") { return {} }
   def edge = int(s.get("side")) * tile_pitch
   def table_bytes = int(s.get("table_bytes"))
   def gpu_bytes = (int(s.get("atlas")) > 0 ? edge * edge * 4 : 0) +
   (int(s.get("indirection")) > 0 ? table_bytes : 0) + (int(s.get("tail")) > 0 ? tail_bytes : 0)
   {"pages":s.get("pages"), "slots":s.get("slots"), "resident":s.get("resident"),
      "queued":s.get("queued"), "uploads":s.get("uploads"), "evictions":s.get("evictions"),
      "runtime":is_dict(s.get("recipe",0)),"baked":s.get("baked"),"selected":s.get("selected"),
      "read_errors":s.get("read_errors"), "cpu_bytes":s.get("slab_bytes"),
      "gpu_bytes":gpu_bytes, "gpu_budget_bytes":edge * edge * 4 + table_bytes + tail_bytes, "live":s.get("live")}
}

fn close(dict s) bool {
   if !s.get("slab") { return true }
   if s.get("attached") {
      if s.get("backend") != gfx.get_active_backend() { return false }
      if s.get("backend") == gfx.BACKEND_VK {
         if vk_state.frame_open() || !vk.wait_idle() { return false }
         _drop_atlas(s)
      }
      def id = int(s.get("tail"))
      if id > 0 {
         if s.get("backend") == gfx.BACKEND_VK { _ = vk_tex.set_texture_protected(id, false) }
         _ = gfx.texture_destroy(id)
      }
   }
   if int(s.get("fd")) >= 0 { sys.sys_close_quiet(int(s.get("fd"))) }
   free(s.get("slab"))
   s["slab"] = 0
   s["attached"] = false
   s["live"] = false
   true
}
