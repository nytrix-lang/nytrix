;; glTF core-PBR channel planning. Only the sampled channels matter: AO.R,
;; roughness.G, metalness.B. Packing never changes the authored UV mapping.
module core.os.render.viewer.graphics.texture.channels(valid_rgba, uniform_word, neutral_word, swatch, constant_uv_words, atlas_uv_words, atlas_rect, atlas_tile, transform_uv, density_stats, pack_orm, bc1_max_error, sampler_signature)
use core
use core.math (sqrt,abs,cos,sin)
use core.os.render.viewer.base.shared as vertex
use core.os.render.viewer.graphics.texture as tx
use core.os.render.viewer.graphics.texture.bcn as bc

fn valid_rgba(any im) bool {
   if !is_dict(im) || int(im.get("channels",0)) != 4 || im.get("linear_hdr",false) { return false }
   def int w = int(im.get("width",0))
   def int h = int(im.get("height",0))
   def data = im.get("data",0)
   w > 0 && h > 0 && w <= 8192 && h <= 8192 && (is_str(data) || is_bytes(data)) && data.len == w*h*4
}

fn _mask(str slot) int {
   if slot == "occlusion" { return 0x000000ff }
   if slot == "metallic_roughness" { return 0x00ffff00 }
   if slot == "emissive" { return 0x00ffffff }
   slot == "base_color" ? 0xffffffff : 0
}

fn uniform_word(any im, str slot) int {
   "Returns a canonical constant RGBA word, or -1 if a sampled channel varies."
   if !valid_rgba(im) { return -1 }
   def int mask = _mask(slot)
   if mask == 0 { return -1 }
   def data = im.get("data")
   def ptr p = __ffi_untag_ptr(data)
   def int word = load32(p,0) & mask
   ;; Length is invariant. Keep the inner scan entirely in typed scalars.
   def int n = int(data.len)
   mut int off = 4
   while off + 16 <= n {
      def int a = load32(p,off), b = load32(p,off+4)
      def int c = load32(p,off+8), d = load32(p,off+12)
      if (((a^word)|(b^word)|(c^word)|(d^word))&mask) != 0 { return -1 }
      off += 16
   }
   while off < n {
      if (load32(p,off)&mask) != word { return -1 }
      off += 4
   }
   ;; Alpha is retained for base colors only; other sampled channels are
   ;; canonicalized so irrelevant source bytes do not split swatch caches.
   slot == "base_color" ? word : (word | 0xff000000)
}

fn neutral_word(int word, str slot) bool {
   if word < 0 { return false }
   if slot == "base_color" { return word == 0xffffffff }
   if slot == "occlusion" { return (word & 255) == 255 }
   if slot == "metallic_roughness" { return (word & 0x00ffff00) == 0x00ffff00 }
   false
}

fn swatch(int word) dict {
   def data = bytes(4)
   store32(data,word,0)
   {"width":1,"height":1,"channels":4,"data":data}
}

fn constant_uv_words(int word) list {
   "A texture-free material slot stores its original RGBA8 sample in word0.
   UV-transform bit 31 is reserved(authored transforms occupy bits 0..30).
   Keeping the sample separate from its factor preserves factor edits and
   avoids a second quantization of color, metallic, roughness or occlusion."
   [word & 0xffffffff,0x80000000]
}

fn atlas_uv_words(int x,int y,int w,int h) list {
   "The base slot's reserved bits 31+30 identify a clamp-only atlas rect."
   if x<0 || y<0 || x>65535 || y>65535 || w<1 || h<1 || w>16383 || h>16383 { return [] }
   [x|(y<<16),0xc0000000|w|(h<<14)]
}

fn atlas_rect(int word0,int word1) list {
   if (word1&0xc0000000)!=0xc0000000 { return [] }
   [word0&65535,(word0>>16)&65535,word1&16383,(word1>>14)&16383]
}

fn atlas_tile(any im) ptr {
   "Opaque BC1 tile with aligned original blocks. The shared atlas adds its
   own one-pixel gutter ; two pixels before and four after the tile place the
   original origin and each following tile on a 4x4 block boundary. The caller
   owns the returned raw allocation."
   if !valid_rgba(im) { return 0 }
   def int w=int(im.get("width")), h=int(im.get("height"))
   if w%4!=0 || h%4!=0 || w>512 || h>512 { return 0 }
   def ptr src=__ffi_untag_ptr(im.get("data"))
   for i in range(w*h) { if load8(src,i*4+3)!=255 { return 0 } }
   def ptr dst=malloc((w+6)*(h+6)*4)
   if !dst { return 0 }
   for y in range(h+6) {
      def int sy=max(0,min(h-1,y-2))
      for x in range(w+6) {
         def int sx=max(0,min(w-1,x-2))
         store32(dst,load32(src,(sy*w+sx)*4),(y*(w+6)+x)*4)
      }
   }
   dst
}

fn transform_uv(f64 u,f64 v,int word0,int word1) list {
   "Matches the packed KHR_texture_transform shader decode."
   if (word1&0x80000000)!=0 || (word0==0 && (word1&0x3fffffff)==0) { return [u,v] }
   def int sx=word1&2047, sy=(word1>>11)&2047, r=(word1>>22)&255
   def f64 x=u*(sx==0 ? 1.0 : float(sx)*64.0/2047.0-32.0)
   def f64 y=v*(sy==0 ? 1.0 : float(sy)*64.0/2047.0-32.0)
   def f64 theta=r==128 ? 0.0 : float(r)*6.283185307179586/255.0-3.141592653589793
   def f64 c=cos(theta), s=sin(theta)
   [c*x+s*y+float(word0&65535)*16.0/65535.0-8.0,-s*x+c*y+float((word0>>16)&65535)*16.0/65535.0-8.0]
}

fn density_stats(ptr verts,int vcnt,ptr inds,int icnt,bool wide,int w,int h) dict {
   "Triangle area texel density in authored world units. Vertices already
   contain world positions and transformed UV0 ; atlas callers pass tile size."
   if !verts || !inds || vcnt<3 || icnt<3 || icnt%3!=0 || w<1 || h<1 { return {} }
   mut f64 world=0.0, texels=0.0, lo=1e30, hi=0.0
   mut int count=0
   mut int i=0
   while i<icnt {
      def int a=wide ? load32(inds,i*4) : load16(inds,i*2)
      def int b=wide ? load32(inds,(i+1)*4) : load16(inds,(i+1)*2)
      def int c=wide ? load32(inds,(i+2)*4) : load16(inds,(i+2)*2)
      if a<0 || b<0 || c<0 || a>=vcnt || b>=vcnt || c>=vcnt { return {} }
      def ptr p=verts+a*vertex.VERTEX_STRIDE, q=verts+b*vertex.VERTEX_STRIDE, r=verts+c*vertex.VERTEX_STRIDE
      def f64 ax=load32_f32(q,0)-load32_f32(p,0), ay=load32_f32(q,4)-load32_f32(p,4), az=load32_f32(q,8)-load32_f32(p,8)
      def f64 bx=load32_f32(r,0)-load32_f32(p,0), by=load32_f32(r,4)-load32_f32(p,4), bz=load32_f32(r,8)-load32_f32(p,8)
      def f64 cx=ay*bz-az*by, cy=az*bx-ax*bz, cz=ax*by-ay*bx
      def f64 area=sqrt(cx*cx+cy*cy+cz*cz)
      if area>1e-12 {
         def f64 au=load32_f32(q,vertex.OFF_U)-load32_f32(p,vertex.OFF_U), av=load32_f32(q,vertex.OFF_V)-load32_f32(p,vertex.OFF_V)
         def f64 bu=load32_f32(r,vertex.OFF_U)-load32_f32(p,vertex.OFF_U), bv=load32_f32(r,vertex.OFF_V)-load32_f32(p,vertex.OFF_V)
         def f64 ta=abs(au*bv-av*bu)*float(w)*float(h)
         def f64 d=sqrt(ta/area)
         if !(d>=0.0 && d<1e30) { return {} }
         world+=area texels+=ta lo=min(lo,d) hi=max(hi,d) count+=1
      }
      i+=3
   }
   count>0 ? {"min":lo,"max":hi,"mean":sqrt(texels/world),"triangles":count} : {}
}

fn pack_orm(any occlusion, any mr) any {
   "Returns an exact linear RGBA image with AO.R, roughness.G, metallic.B."
   if !valid_rgba(occlusion) || !valid_rgba(mr) { return 0 }
   def int w = int(mr.get("width"))
   def int h = int(mr.get("height"))
   if w != int(occlusion.get("width")) || h != int(occlusion.get("height")) { return 0 }
   def ptr a = __ffi_untag_ptr(occlusion.get("data"))
   def ptr m = __ffi_untag_ptr(mr.get("data"))
   def data = bytes(w*h*4)
   if !data { return 0 }
   def ptr dst = __ffi_untag_ptr(data)
   mut int off = 0
   while off < w*h*4 {
      store32(dst,0xff000000 | (load32(m,off)&0x00ffff00) | load8(a,off),off)
      off += 4
   }
   {"width":w,"height":h,"channels":4,"data":data}
}

@inline
fn _decode565_rgb(int v) int {
   def int r=(v>>11)&31,g=(v>>5)&63,b=v&31
   ((r<<3)|(r>>2)) | (((g<<2)|(g>>4))<<8) | (((b<<3)|(b>>2))<<16)
}

@inline
fn _mix_rgb(int a,int b) int {
   ;; Interpolation in integer byte channels, matching BC1's four colors.
   def int r=(2*(a&255)+(b&255))/3
   def int g=(2*((a>>8)&255)+((b>>8)&255))/3
   def int bl=(2*((a>>16)&255)+((b>>16)&255))/3
   r|(g<<8)|(bl<<16)
}

@inline
fn _byte_error(int a,int b) int {
   def int d=(a&255)-(b&255)
   d<0 ? -d : d
}

fn _level_error(ptr src, int w, int h, ptr blocks, int limit) int {
   mut int worst=0,y=0,off=0
   while y<h {
      mut int x=0
      while x<w {
         def int c0=load16(blocks,off),c1=load16(blocks,off+2)
         def int indices=load32(blocks,off+4)
         if c0<=c1 { return 255 }
         ;; Decode the invariant block palette once, not once per texel.
         def int a=_decode565_rgb(c0),b=_decode565_rgb(c1)
         def int c=_mix_rgb(a,b),d=_mix_rgb(b,a)
         mut int i=0
         while i<16 {
            def int px=x+(i&3),py=y+(i>>2)
            def int sx=px<w ? px : w-1,sy=py<h ? py : h-1
            def int ix=(indices>>(2*i))&3
            def int decoded=ix==0 ? a : (ix==1 ? b : (ix==2 ? c : d))
            def int word=load32(src,(sy*w+sx)*4)
            ;; Retain RGB traversal and early rejection order. The returned
            ;; error on a rejected image remains exactly the first overflow.
            def int er=_byte_error(decoded,word)
            if er>worst { worst=er }
            if worst>limit { return worst }
            def int eg=_byte_error(decoded>>8,word>>8)
            if eg>worst { worst=eg }
            if worst>limit { return worst }
            def int eb=_byte_error(decoded>>16,word>>16)
            if eb>worst { worst=eb }
            if worst>limit { return worst }
            i+=1
         }
         off+=8
         x+=4
      }
      y+=4
   }
   worst
}

fn bc1_max_error(any im, bool mips, int limit=8) int {
   "Checks every RGB channel of every encoded mip. Reject uncorrelated
   scalar maps that cannot share a four-color BC1 palette faithfully."
   if !valid_rgba(im) { return 255 }
   mut int w = int(im.get("width"))
   mut int h = int(im.get("height"))
   mut ptr src = __ffi_untag_ptr(im.get("data"))
   def int n = tx.bc_level_bytes(w,h,131)
   def ptr blocks = malloc(n)
   def int tail_n = mips ? tx.rgba_mip_total_bytes(w,h)-w*h*4 : 0
   def ptr tail = tail_n>0 ? malloc(tail_n) : 0
   if !blocks || (tail_n>0 && !tail) {
      if blocks { free(blocks) }
      if tail { free(tail) }
      return 255
   }
   mut int worst = 0
   mut int tail_off = 0
   while true {
      if !bc.encode_into(src,w,h,131,false,blocks,tx.bc_level_bytes(w,h,131)) { worst=255 break }
      def int error=_level_error(src,w,h,blocks,limit)
      if error>worst { worst=error }
      if worst>limit || !mips || (w==1 && h==1) { break }
      def int nw=max(1,w>>1)
      def int nh=max(1,h>>1)
      def ptr dst=tail+tail_off
      ;; Exactly the same linear area downsampler as the real BC encoder.
      bc._downsample(src,w,h,dst,nw,nh,131)
      tail_off += nw*nh*4
      src=dst w=nw h=nh
   }
   free(blocks)
   if tail { free(tail) }
   worst
}

fn sampler_signature(dict spec, str slot, bool default_mips, bool predecode) list {
   def s=spec.get(slot+"_sampler",0)
   def bool has_s=is_dict(s)
   def int mag=int(has_s ? s.get("mag_filter",-1) : -1)
   def int minf=int(has_s ? s.get("min_filter",-1) : -1)
   def int ws=int(has_s ? s.get("wrap_s",10497) : 10497)
   def int wt=int(has_s ? s.get("wrap_t",10497) : 10497)
   def bool mip=default_mips || (has_s && bool(s.get("min_uses_mips",false)))
   mut int f=int(spec.get(slot+"_filter",-1))
   if f<0 {
      f=1
      if has_s {
         def bool nearest=bool(s.get("mag_nearest",false)) || bool(s.get("min_nearest",false))
         def bool linear=bool(s.get("mag_linear",false)) || bool(s.get("min_linear",false)) || bool(s.get("min_uses_mips",false))
         if nearest && (predecode || !linear) { f=0 }
      }
   }
   [f,ws,wt,mip,mag,minf]
}
