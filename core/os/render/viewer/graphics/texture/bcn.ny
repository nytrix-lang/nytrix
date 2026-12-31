;; Deterministic CPU encoder for tightly packed GPU block textures. Encodes
;; one 4x4 RGBA block at a time into a preallocated output, replicating edges.
module core.os.render.viewer.graphics.texture.bcn(select_format, encode_rgba, encode_into, normal_compatible, format_matches_usage, red_mask_usage,
   encode_hdr_into, half_mip_bytes, generate_half_mips)
use core
use core.math (sqrt)
use core.math.parse.img.hdr as hdr
use core.os.render.viewer.graphics.texture as tex

fn normal_compatible(ptr pixels, int w, int h) bool {
   "BC5 can reconstruct positive Z only; keep nonunit or negative-Z normals as RGB."
   if !pixels || w <= 0 || h <= 0 { return false }
   def int n=w*h*4
   mut int off = 0
   while off < n {
      def int x = (load8(pixels, off) & 255) * 2 - 255
      def int y = (load8(pixels, off + 1) & 255) * 2 - 255
      def int z = (load8(pixels, off + 2) & 255) * 2 - 255
      def int len2 = x * x + y * y + z * z
      ;; Quantization and authoring tolerances; reject normals that cannot be
      ;; recovered from XY rather than silently changing the lighting.
      if z < 0 || len2 < 59000 || len2 > 71000 { return false }
      off += 4
   }
   true
}

fn red_mask_usage(str usage) bool {
   usage == "occlusion" || usage == "clearcoat" || usage == "iridescence" || usage == "transmission" || usage == "mask"
}

fn select_format(ptr pixels, int w, int h, str usage, int rgba_format) int {
   "Choose a block format only when its channels satisfy the material contract."
   if !pixels || w <= 0 || h <= 0 || w > 32768 || h > 32768 || (rgba_format != 37 && rgba_format != 43) { return 0 }
   if usage == "normal" || usage == "clearcoat_normal" {
      return rgba_format == 37 && normal_compatible(pixels, w, h) ? 141 : 0
   }
   ;; Occlusion's shader reads R; other scalar glTF extensions can use G/A.
   if red_mask_usage(usage) { return rgba_format == 37 ? 139 : 0 }
   if usage == "" { return 0 }
   if usage == "hero" || usage == "ui" { return rgba_format == 43 ? 146 : 145 }
   def int n=w*h*4
   mut int off = 3
   mut bool alpha = false
   while off < n {
      if (load8(pixels, off) & 255) != 255 { alpha = true break }
      off += 4
   }
   ;; Use BC3 for every nonopaque texel, including alpha masks. BC1 uses
   ;; its four-color opaque variant. Preserve the full RGB channels of ORM.
   if alpha { return rgba_format == 43 ? 138 : 137 }
   return rgba_format == 43 ? 132 : 131
}

fn format_matches_usage(int format, str usage, int rgba_format) bool {
   "Checks a cached automatic encoding against the same material contract."
   if usage == "normal" || usage == "clearcoat_normal" { return rgba_format == 37 && format == 141 }
   if red_mask_usage(usage) { return rgba_format == 37 && format == 139 }
   if usage == "hero" || usage == "ui" { return format == (rgba_format == 43 ? 146 : 145) }
   if usage == "" { return false }
   if rgba_format == 43 { return format == 132 || format == 138 }
   if rgba_format == 37 { return format == 131 || format == 137 }
   false
}

@inline
fn _byte(ptr p, int off) int { load8(p, off) & 255 }

@inline
fn _rgb565(int r, int g, int b) int {
   (((r * 31 + 127) / 255) << 11) | (((g * 63 + 127) / 255) << 5) | ((b * 31 + 127) / 255)
}

fn _unpack565(ptr palette, int off, int v) {
   def int r = (v >> 11) & 31
   def int g = (v >> 5) & 63
   def int b = v & 31
   store8(palette, (r << 3) | (r >> 2), off)
   store8(palette, (g << 2) | (g >> 4), off + 1)
   store8(palette, (b << 3) | (b >> 2), off + 2)
}

@inline
fn _rgb_error(int r,int g,int b,int word) int {
   def int dr=r-(word&255), dg=g-((word>>8)&255), db=b-((word>>16)&255)
   dr*dr+dg*dg+db*db
}

fn _color_block(ptr block, ptr out, ptr palette) {
   ;; Record the first extrema on all channels during the same scan.
   ;; Ties and axis selection are exactly those of the original encoder.
   mut int rmin=255,gmin=255,bmin=255,rmax=0,gmax=0,bmax=0
   mut int rlo=0,glo=0,blo=0,rhi=0,ghi=0,bhi=0
   mut int i=0
   while i<16 {
      def int word=load32(block,i*4)
      def int r=word&255,g=(word>>8)&255,b=(word>>16)&255
      if r<rmin { rmin=r rlo=i }
      if g<gmin { gmin=g glo=i }
      if b<bmin { bmin=b blo=i }
      if r>rmax { rmax=r rhi=i }
      if g>gmax { gmax=g ghi=i }
      if b>bmax { bmax=b bhi=i }
      i+=1
   }
   def int dr=rmax-rmin,dg=gmax-gmin,db=bmax-bmin
   def int axis=dr>=dg && dr>=db ? 0 : (dg>=db ? 1 : 2)
   def int low=axis==0 ? rlo : (axis==1 ? glo : blo)
   def int high=axis==0 ? rhi : (axis==1 ? ghi : bhi)
   def int a=_rgb565(_byte(block,high*4),_byte(block,high*4+1),_byte(block,high*4+2))
   def int b=_rgb565(_byte(block,low*4),_byte(block,low*4+1),_byte(block,low*4+2))
   mut int c0=a>b ? a : b,c1=a<b ? a : b
   if c0==c1 { if c0<65535 { c0+=1 } else { c1-=1 } }
   store16(out,c0,0) store16(out,c1,2)
   _unpack565(palette,0,c0) _unpack565(palette,4,c1)
   i=0
   while i<3 {
      def int q0=_byte(palette,i),q1=_byte(palette,4+i)
      store8(palette,(2*q0+q1)/3,8+i)
      store8(palette,(q0+2*q1)/3,12+i)
      i+=1
   }
   ;; The four decoded RGB endpoints are uniform over this block.
   def int p0=load32(palette,0),p1=load32(palette,4),p2=load32(palette,8),p3=load32(palette,12)
   mut int bits=0
   i=0
   while i<16 {
      def int word=load32(block,i*4)
      def int r=word&255,g=(word>>8)&255,b=(word>>16)&255
      mut int best=0,error=_rgb_error(r,g,b,p0)
      def int e1=_rgb_error(r,g,b,p1),e2=_rgb_error(r,g,b,p2),e3=_rgb_error(r,g,b,p3)
      if e1<error { error=e1 best=1 }
      if e2<error { error=e2 best=2 }
      if e3<error { best=3 }
      bits=bits|(best<<(2*i))
      i+=1
   }
   store32(out,bits,4)
}

fn _scalar_block(ptr block, ptr out, ptr palette, int channel) {
   mut int lo = 255
   mut int hi = 0
   mut int i = 0
   while i < 16 {
      def int v = _byte(block, i * 4 + channel)
      if v<lo { lo=v }
      if v>hi { hi=v }
      i += 1
   }
   store8(out, hi, 0) store8(out, lo, 1)
   ;; All palette entries equal the constant endpoint: the original
   ;; first-minimum tie break selects index zero for every sample.
   if hi==lo { memset(out+2,0,6) return }
   store8(palette, hi, 0) store8(palette, lo, 1)
   i = 0
   while i < 6 {
      store8(palette, ((6 - i) * hi + (i + 1) * lo + 3) / 7, i + 2)
      i += 1
   }
   mut int bits = 0
   i = 0
   while i < 16 {
      def int v = _byte(block, i * 4 + channel)
      mut int best = 0
      mut int err = 256
      mut int j = 0
      while j < 8 {
         def int d=v-_byte(palette,j)
         def int e=d<0 ? -d : d
         if e < err { err = e best = j }
         j += 1
      }
      bits = bits | (best << (3 * i))
      i += 1
   }
   i = 0
   while i < 6 { store8(out, (bits >> (8 * i)) & 255, i + 2) i += 1 }
}

@inline
fn _put_bits(ptr out, int bit, int count, int v) {
   ;; Mode 6 writes fields of at most seven bits. OR them into the
   ;; zeroed block in at most two byte stores, without an unaligned
   ;; word access beyond the final byte.
   def int off=bit>>3, shift=bit&7
   def int field=(v&((1<<count)-1))<<shift
   store8(out,_byte(out,off)|(field&255),off)
   if shift+count>8 {
      store8(out,_byte(out,off+1)|(field>>8),off+1)
   }
}

fn _bc7_block(ptr block, ptr out, ptr palette) {
   ;; BC7 mode 6: one subset, RGBA endpoints, one p-bit per endpoint and
   ;; sixteen interpolation weights. The first index has only three bits.
   mut int axis = 0
   mut int spread = -1
   mut int low = 0
   mut int high = 0
   mut int c = 0
   while c < 4 {
      mut int mn = 0
      mut int mx = 0
      mut int i = 1
      while i < 16 {
         if _byte(block, i * 4 + c) < _byte(block, mn * 4 + c) { mn = i }
         if _byte(block, i * 4 + c) > _byte(block, mx * 4 + c) { mx = i }
         i += 1
      }
      def int delta = _byte(block, mx * 4 + c) - _byte(block, mn * 4 + c)
      if delta > spread { spread = delta axis = c low = mn high = mx }
      c += 1
   }
   ;; Quantize each endpoint to seven bits plus a common p-bit, selecting
   ;; the parity with fewer one-unit component errors.
   mut int p0 = 0
   mut int p1 = 0
   c = 0
   while c < 4 {
      p0 += _byte(block, low * 4 + c) & 1
      p1 += _byte(block, high * 4 + c) & 1
      c += 1
   }
   p0 = p0 >= 2 ? 1 : 0
   p1 = p1 >= 2 ? 1 : 0
   ;; Store the quantized endpoints in the final two palette slots before
   ;; interpolation. Every component has the same p-bit at that endpoint.
   c = 0
   while c < 4 {
      store8(palette, (_byte(block, low * 4 + c) & 254) | p0, c)
      store8(palette, (_byte(block, high * 4 + c) & 254) | p1, 60 + c)
      c += 1
   }
   mut int j = 1
   while j < 15 {
      def int weight = (64 * j + 7) / 15
      c = 0
      while c < 4 {
         store8(palette, ((64 - weight) * _byte(palette, c) + weight * _byte(palette, 60 + c) + 32) >> 6, j * 4 + c)
         c += 1
      }
      j += 1
   }
   mut int indices=0,indices_hi=0
   mut int i=0
   while i<16 {
      def int word=load32(block,i*4)
      def int r=word&255,g=(word>>8)&255,b=(word>>16)&255,a=(word>>24)&255
      mut int best=0,err=300000
      j=0
      while j<16 {
         def int q=load32(palette,j*4)
         def int da=a-((q>>24)&255)
         def int e=_rgb_error(r,g,b,q)+da*da
         if e<err { err=e best=j }
         j+=1
      }
      if i<8 { indices=indices|(best<<(4*i)) }
      else { indices_hi=indices_hi|(best<<(4*(i-8))) }
      i+=1
   }
   def bool swap = (indices & 15) >= 8
   memset(out, 0, 16)
   store8(out, 64, 0)
   c = 0
   while c < 4 {
      _put_bits(out, 7 + c * 14, 7, _byte(palette, (swap ? 60 : 0) + c) >> 1)
      _put_bits(out, 14 + c * 14, 7, _byte(palette, (swap ? 0 : 60) + c) >> 1)
      c += 1
   }
   _put_bits(out, 63, 1, swap ? p1 : p0)
   _put_bits(out, 64, 1, swap ? p0 : p1)
   i = 0
   while i < 16 {
      def int ix = i < 8 ? (indices >> (4 * i)) & 15 : (indices_hi >> (4 * (i - 8))) & 15
      _put_bits(out, i == 0 ? 65 : 64 + 4 * i, i == 0 ? 3 : 4, swap ? 15 - ix : ix)
      i += 1
   }
}

fn _encode_level(ptr src, int w, int h, int format, ptr out, ptr block, ptr palette) {
   def int size = tex.bc_block_bytes(format)
   mut int by = 0
   mut int off = 0
   while by < h {
      mut int bx = 0
      while bx < w {
         mut int y = 0
         while y < 4 {
            def int sy=by+y<h ? by+y : h-1
            def int row=sy*w*4
            if bx+4<=w {
               def int from=row+bx*4
               def int to=y*16
               store32(block,load32(src,from),to)
               store32(block,load32(src,from+4),to+4)
               store32(block,load32(src,from+8),to+8)
               store32(block,load32(src,from+12),to+12)
            } else {
               mut int x=0
               while x<4 {
                  def int sx=bx+x<w ? bx+x : w-1
                  store32(block,load32(src,row+sx*4),(y*4+x)*4)
                  x+=1
               }
            }
            y += 1
         }
         def ptr dst = out + off
         if format == 145 || format == 146 { _bc7_block(block, dst, palette) }
         elif format == 139 { _scalar_block(block, dst, palette, 0) }
         elif format == 141 {
            _scalar_block(block, dst, palette, 0)
            _scalar_block(block, dst + 8, palette, 1)
         } elif format == 137 || format == 138 {
            _scalar_block(block, dst, palette, 3)
            _color_block(block, dst + 8, palette)
         } else { _color_block(block, dst, palette) }
         off += size
         bx += 4
      }
      by += 4
   }
}

fn _downsample(ptr src, int w, int h, ptr dst, int nw, int nh, int format) {
   ;; Area coverage includes odd source edges. Average sRGB in linear light;
   ;; normal mip vectors are averaged and normalized before encoding XY.
   def bool srgb=tex.bc_is_srgb(format)
   mut int y = 0
   while y < nh {
      def int sy = y * h / nh
      def int ey = (y + 1) * h / nh
      mut int x = 0
      while x < nw {
         def int sx = x * w / nw
         def int ex = (x + 1) * w / nw
         mut int a = 0
         mut f64 r = 0.0
         mut f64 g = 0.0
         mut f64 b = 0.0
         mut int yy = sy
         while yy < ey {
            mut int xx = sx
            while xx < ex {
               def int off = (yy * w + xx) * 4
               if srgb {
                  r += tex.srgb_to_linear_chan(float(_byte(src, off)) / 255.0)
                  g += tex.srgb_to_linear_chan(float(_byte(src, off + 1)) / 255.0)
                  b += tex.srgb_to_linear_chan(float(_byte(src, off + 2)) / 255.0)
               } else {
                  r += float(_byte(src, off))
                  g += float(_byte(src, off + 1))
                  b += float(_byte(src, off + 2))
               }
               a += _byte(src, off + 3)
               xx += 1
            }
            yy += 1
         }
         def int n = (ex - sx) * (ey - sy)
         def int dp = (y * nw + x) * 4
         if srgb {
            store8(dst, tex.linear_to_srgb_u8(r / float(n)), dp)
            store8(dst, tex.linear_to_srgb_u8(g / float(n)), dp + 1)
            store8(dst, tex.linear_to_srgb_u8(b / float(n)), dp + 2)
         } elif format == 141 {
            r = r / float(n) * 2.0 - 255.0
            g = g / float(n) * 2.0 - 255.0
            b = b / float(n) * 2.0 - 255.0
            def f64 len = sqrt(r * r + g * g + b * b)
            if len > 0.001 {
               store8(dst, int(127.5 + 127.5 * r / len + 0.5), dp)
               store8(dst, int(127.5 + 127.5 * g / len + 0.5), dp + 1)
               store8(dst, int(127.5 + 127.5 * b / len + 0.5), dp + 2)
            } else {
               store8(dst, 128, dp) store8(dst, 128, dp + 1) store8(dst, 255, dp + 2)
            }
         } else {
            store8(dst, int(r / float(n) + 0.5), dp)
            store8(dst, int(g / float(n) + 0.5), dp + 1)
            store8(dst, int(b / float(n) + 0.5), dp + 2)
         }
         store8(dst, (a + n / 2) / n, dp + 3)
         x += 1
      }
      y += 1
   }
}

fn encode_into(ptr pixels, int w, int h, int format, bool mips, ptr dst, int capacity) bool {
   "Encodes into caller-owned native block storage; no per-block allocations."
   if !pixels || !dst || w <= 0 || h <= 0 || w > 32768 || h > 32768 { return false }
   if format != 131 && format != 132 && format != 137 && format != 138 && format != 139 && format != 141 && format != 145 && format != 146 { return false }
   def int levels = mips ? tex.rgba_mip_level_count(w, h) : 1
   def int total = tex.bc_mip_bytes(w, h, format, levels)
   if total <= 0 || total != capacity { return false }
   def ptr scratch = zalloc(128)
   if !scratch { return false }
   def ptr palette = scratch + 64
   mut ptr src = pixels
   ;; Allocate the complete RGBA tail once, never overwrite a mip being read.
   mut ptr tail = 0
   if levels > 1 { tail = malloc(tex.rgba_mip_total_bytes(w, h) - w * h * 4) }
   if levels > 1 && !tail { free(scratch) return false }
   mut int cw = w
   mut int ch = h
   mut int level = 0
   mut int off = 0
   mut int tail_off = 0
   while level < levels {
      _encode_level(src, cw, ch, format, dst + off, scratch, palette)
      off += tex.bc_level_bytes(cw, ch, format)
      level += 1
      if level < levels {
         def int nw = max(1, cw >> 1)
         def int nh = max(1, ch >> 1)
         def ptr next = tail + tail_off
         _downsample(src, cw, ch, next, nw, nh, format)
         src = next
         tail_off += nw * nh * 4
         cw = nw ch = nh
      }
   }
   if tail { free(tail) }
   free(scratch)
   true
}

fn encode_rgba(ptr pixels, int w, int h, int format, bool mips=false) bytes {
   "Returns managed bytes of exact native BC block data."
   def int levels = mips ? tex.rgba_mip_level_count(w, h) : 1
   def int total = tex.bc_mip_bytes(w, h, format, levels)
   if total <= 0 { return bytes(0) }
   def out = bytes(total)
   if !out { return bytes(0) }
   if !encode_into(pixels, w, h, format, mips, __ffi_untag_ptr(out), total) { return bytes(0) }
   out
}

;; Deterministic BC6H unsigned mode 11 (one subset, explicit RGB10 endpoints,
;; four-bit indices with a three-bit anchor). Linear HDR, never RGBA8.
@inline
fn _bc6_unquant(int q) int {
   if q == 0 { return 0 }
   if q == 1023 { return 65535 }
   (q * 65536 + 32768) >> 10
}

@inline
fn _bc6_quant(int h) int {
   if h == 0 { return 0 }
   if h >= 31743 { return 1023 }
   ;; Invert the normative unquantize and finish-unquantize operations.
   max(0, min(1023, (h * 1024 + 15872) / 31744))
}

fn _bc6_bits(ptr dst, int pos, int count, int v) {
   mut int i = 0
   while i < count {
      def int at = pos + i
      if (v & (1 << i)) != 0 { store8(dst, load8(dst, at >> 3) | (1 << (at & 7)), at >> 3) }
      i += 1
   }
}

fn _bc6_block(ptr block, ptr dst, ptr pal) {
   ;; Fit endpoint texels along the widest half-code axis (roughly logarithmic
   ;; for normal values). Index fitting uses the actual BC6H decode palette.
   mut int axis = 0
   mut int spread = -1
   mut int lo = 0
   mut int hi = 0
   mut int c = 0
   while c < 3 {
      mut int mn = 0
      mut int mx = 0
      mut int i = 1
      while i < 16 {
         if load16(block, i * 8 + c * 2) < load16(block, mn * 8 + c * 2) { mn = i }
         if load16(block, i * 8 + c * 2) > load16(block, mx * 8 + c * 2) { mx = i }
         i += 1
      }
      def int d = load16(block, mx * 8 + c * 2) - load16(block, mn * 8 + c * 2)
      if d > spread { spread = d axis = c lo = mn hi = mx }
      c += 1
   }
   c = 0
   while c < 3 {
      def int a = _bc6_quant(load16(block, lo * 8 + 2 * c))
      def int b = _bc6_quant(load16(block, hi * 8 + 2 * c))
      store16(pal, a, 128 + c * 2)
      store16(pal, b, 134 + c * 2)
      def int ua = _bc6_unquant(a)
      def int ub = _bc6_unquant(b)
      mut int j = 0
      while j < 16 {
         def int weight = (64 * j + 7) / 15
         def int h = (((ua * (64 - weight) + ub * weight + 32) >> 6) * 31) >> 6
         store16(pal, h, j * 8 + c * 2)
         j += 1
      }
      c += 1
   }
   def int ar = load16(pal, 0)
   def int ag = load16(pal, 2)
   def int ab = load16(pal, 4)
   def int vr = load16(pal, 120) - ar
   def int vg = load16(pal, 122) - ag
   def int vb = load16(pal, 124) - ab
   def int len2 = vr*vr + vg*vg + vb*vb
   mut int i = 0
   while i < 16 {
      def int r = load16(block, i * 8)
      def int g = load16(block, i * 8 + 2)
      def int b = load16(block, i * 8 + 4)
      ;; Project to the decoded endpoint line. The four-bit weight table
      ;; differs from uniform spacing by at most half a weight unit. Search
      ;; the adjacent candidates to account for integer decode rounding.
      def int projection = (r-ar)*vr + (g-ag)*vg + (b-ab)*vb
      def int center = len2 > 0 ? max(0,min(15,(projection*15 + len2/2)/len2)) : 0
      mut int best = center
      mut int err = 4000000000
      mut int j = max(0,center-1)
      def int end = min(15,center+1)
      while j <= end {
         def int dr = r - load16(pal, j * 8)
         def int dg = g - load16(pal, j * 8 + 2)
         def int db = b - load16(pal, j * 8 + 4)
         def int e = dr * dr + dg * dg + db * db
         if e < err { err = e best = j }
         j += 1
      }
      store8(pal, best, 140 + i)
      i += 1
   }
   def bool swap = load8(pal, 140) >= 8
   memset(dst, 0, 16)
   store8(dst, 3, 0)
   c = 0
   while c < 3 {
      _bc6_bits(dst, 5 + c * 10, 10, load16(pal, (swap ? 134 : 128) + c * 2))
      _bc6_bits(dst, 35 + c * 10, 10, load16(pal, (swap ? 128 : 134) + c * 2))
      c += 1
   }
   i = 0
   while i < 16 {
      def int ix = load8(pal, 140 + i)
      _bc6_bits(dst, i == 0 ? 65 : 64 + i * 4, i == 0 ? 3 : 4, swap ? 15 - ix : ix)
      i += 1
   }
}

fn _bc6_level(ptr src, int w, int h, ptr dst, ptr scratch) {
   mut int y = 0
   mut int off = 0
   while y < h {
      mut int x = 0
      while x < w {
         mut int i = 0
         while i < 16 {
            def int from = (min(y + i / 4, h - 1) * w + min(x + i % 4, w - 1)) * 8
            mut int c = 0
            while c < 3 {
               store16(scratch, hdr.clean_half(load16(src, from + c * 2)), i * 8 + c * 2)
               c += 1
            }
            i += 1
         }
         _bc6_block(scratch, dst + off, scratch + 128)
         off += 16
         x += 4
      }
      y += 4
   }
}

fn half_mip_bytes(int w, int h, bool mips) int {
   if w <= 0 || h <= 0 || w > 32768 || h > 32768 { return 0 }
   mips ? tex.rgba_mip_total_bytes(w, h) * 2 : w * h * 8
}

fn _downsample_half(ptr src, int w, int h, ptr dst, int nw, int nh) {
   mut int y = 0
   while y < nh {
      def int sy = y * h / nh
      def int ey = (y + 1) * h / nh
      mut int x = 0
      while x < nw {
         def int sx = x * w / nw
         def int ex = (x + 1) * w / nw
         def int n = (ex - sx) * (ey - sy)
         mut int c = 0
         while c < 3 {
            mut int sum = 0
            mut int yy = sy
            while yy < ey {
               mut int xx = sx
               while xx < ex {
                  sum += hdr.half_units(load16(src, (yy * w + xx) * 8 + c * 2))
                  xx += 1
               }
               yy += 1
            }
            store16(dst, hdr.average_half_units(sum,n), (y * nw + x) * 8 + c * 2)
            c += 1
         }
         store16(dst, 0x3c00, (y * nw + x) * 8 + 6)
         x += 1
      }
      y += 1
   }
}

fn generate_half_mips(ptr src, int w, int h, ptr dst, int capacity) bool {
   if !src || !dst || capacity != half_mip_bytes(w, h, true) || capacity <= 0 { return false }
   memcpy(dst, src, w * h * 8)
   mut int cw = w
   mut int ch = h
   mut int off = w * h * 8
   mut ptr prev = dst
   while cw > 1 || ch > 1 {
      def int nw = max(1, cw >> 1)
      def int nh = max(1, ch >> 1)
      def ptr next = dst + off
      _downsample_half(prev, cw, ch, next, nw, nh)
      off += nw * nh * 8
      prev = next
      cw = nw ch = nh
   }
   true
}

fn encode_hdr_into(ptr src, int w, int h, bool mips, ptr dst, int capacity) bool {
   if !src || !dst || w <= 0 || h <= 0 || w > 32768 || h > 32768 { return false }
   def int levels = mips ? tex.rgba_mip_level_count(w, h) : 1
   if capacity != tex.bc_mip_bytes(w, h, 143, levels) { return false }
   def ptr scratch = zalloc(288)
   if !scratch { return false }
   def int tail_bytes = mips ? half_mip_bytes(w, h, true) - w * h * 8 : 0
   def ptr tail = tail_bytes > 0 ? malloc(tail_bytes) : 0
   if tail_bytes > 0 && !tail { free(scratch) return false }
   mut ptr prev = src
   mut int cw = w
   mut int ch = h
   mut int off = 0
   mut int toff = 0
   mut int level = 0
   while level < levels {
      _bc6_level(prev, cw, ch, dst + off, scratch)
      off += tex.bc_level_bytes(cw, ch, 143)
      level += 1
      if level < levels {
         def int nw = max(1, cw >> 1)
         def int nh = max(1, ch >> 1)
         def ptr next = tail + toff
         _downsample_half(prev, cw, ch, next, nw, nh)
         prev = next
         toff += nw * nh * 8
         cw = nw ch = nh
      }
   }
   if tail { free(tail) }
   free(scratch)
   true
}
