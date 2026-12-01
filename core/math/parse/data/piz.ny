;; Keywords: data compression piz huffman wavelet exr openexr
;; OpenEXR PIZ scanline decompression, with unit channel sampling.
;; References:
;; - OpenEXR technical introduction, "PIZ" compression
;; - core.math.parse.data.huffman
;; - core.math.parse.img.exr
module core.math.parse.data.piz(decompress)
use core
use core.math.parse.data.huffman as huffman

fn _u16(str s, int p) int {
   load8(s,p) | (load8(s,p+1)<<8)
}

fn _u32(str s, int p) int {
   _u16(s,p) | (_u16(s,p+2)<<16)
}

;; MSB-first bits. The final partial byte is zero-padded by the writer.
fn _peek(str s, int pos, int end, int n) int {
   def int at = pos >> 3
   def int shift = pos & 7
   mut int v = load8(s,at) << 16
   if at+1 < end { v = v | (load8(s,at+1)<<8) }
   if at+2 < end { v = v | load8(s,at+2) }
   (v >> (24-shift-n)) & ((1<<n)-1)
}

;; OpenEXR uses reverse canonical codes: short codes sort above long
;; codes when left aligned. The highest symbol is a repeat escape.
fn _huffman(str s, int start, int size, ptr out, int words) bool {
   if size < 20 { return false }
   def int lo = _u32(s,start)
   def int hi = _u32(s,start+4)
   def int table_size = _u32(s,start+8)
   def int bits = _u32(s,start+12)
   if lo < 0 || hi < lo || hi > 65536 || table_size < 1 || bits < 1 { return false }
   if table_size > size-20 || (bits+7)/8 > size-20-table_size { return false }
   def int table_end = start+20+table_size
   def int stream_end = table_end+((bits+7)>>3)
   def lens = zalloc(65537)
   if !lens { return false }
   defer { free(lens) }
   mut int pos = (start+20)*8
   def int table_bits = table_end*8
   mut int sym = lo
   while sym <= hi {
      if pos+6 > table_bits { return false }
      def int n = _peek(s,pos,table_end,6)
      pos += 6
      if n >= 59 {
         mut int run = n-57
         if n == 63 {
            if pos+8 > table_bits { return false }
            run = _peek(s,pos,table_end,8)+6
            pos += 8
         }
         if run > hi-sym+1 { return false }
         sym += run
      } else {
         store8(lens,n,sym)
         sym += 1
      }
   }
   if ((pos+7)>>3) != table_end || load8(lens,hi) == 0 { return false }
   def t = huffman.canonical_ptr(lens, hi+1, 58, true, true, false)
   if !t {
      return false
   }
   defer { free(t[0]) }
   def fast = huffman.build_fast(t, 12)
   if !fast {
      return false
   }
   defer { free(fast) }
   def counts = t[1]
   def bases = t[3]
   def offsets = t[4]
   def symbols = t[5]
   pos = table_end*8
   def int limit = pos+bits
   mut int written = 0
   mut int prev = 0
   ;; Keep a 24-bit MSB-first reservoir; refill only when a lookup needs bits.
   mut int reservoir = 0
   mut int held = 0
   mut int next_byte = table_end
   while pos < limit {
      while held < 12 && next_byte < stream_end {
         reservoir = ((reservoir & ((1<<held)-1))<<8)|load8(s,next_byte)
         held += 8
         next_byte += 1
      }
      def int prefix = held >= 12 ? (reservoir>>(held-12))&4095 : (reservoir & ((1<<held)-1))<<(12-held)
      def int entry = load32(fast,prefix*4)
      def int nlen = entry & 63
      if nlen != 0 {
         if pos+nlen > limit {
            return false
         }
         sym = entry>>6
         pos += nlen
         held -= nlen
      } else {
         mut int code = 0
         mut int n = 0
         sym = -1
         while n < 58 && pos < limit {
            code = (code<<1)|_peek(s,pos,stream_end,1)
            pos += 1
            n += 1
            def int k = code-int(load64(bases, n*8))
            if k >= 0 && k < int(load64(counts, n*8)) {
               sym = int(load32(symbols, (int(load64(offsets, n*8)) + k)*4))
               break
            }
         }
         if sym < 0 {
            return false
         }
         held = 0
         next_byte = pos>>3
         if (pos&7) != 0 {
            reservoir = load8(s,next_byte)
            held = 8-(pos&7)
            next_byte += 1
         }
      }
      if sym == hi {
         if written == 0 || pos+8 > limit {
            return false
         }
         def int run = _peek(s,pos,stream_end,8)
         pos += 8
         held = 0
         next_byte = pos>>3
         if (pos&7) != 0 {
            reservoir = load8(s,next_byte)
            held = 8-(pos&7)
            next_byte += 1
         }
         if run > words-written {
            return false
         }
         mut int i = 0
         while i < run {
            store16(out,prev,written*2)
            written += 1
            i += 1
         }
      } else {
         if sym > 65535 || written >= words {
            return false
         }
         store16(out,sym,written*2)
         prev = sym
         written += 1
      }
   }
   written == words
}

fn _pair(int l, int h, bool small) int {
   mut int a = 0
   mut int b = 0
   if small {
      def int ls = (l & 32768) != 0 ? l-65536 : l
      def int hs = (h & 32768) != 0 ? h-65536 : h
      ;; Bias before shifting to avoid depending on signed shift behavior.
      a = ls+(hs & 1)+((hs+65536)>>1)-32768
      b = a-hs
   } else {
      b = (l-(h>>1)) & 65535
      a = h+b-32768
   }
   (a & 65535) | ((b & 65535)<<16)
}

fn _edge(ptr buf, int a, int b, bool small) {
   def int v = _pair(load16(buf,a)&65535,load16(buf,b)&65535,small)
   store16(buf,v&65535,a)
   store16(buf,(v>>16)&65535,b)
}

fn _wavelet(ptr buf, int width, int rows, int stride, bool small) {
   def int n = width < rows ? width : rows
   def int ox = stride*2
   def int oy = width*ox
   mut int p = 1
   while p <= n { p = p << 1 }
   p = p >> 2
   while p >= 1 {
      def int p2 = p*2
      mut int y = 0
      while y <= rows-p2 {
         mut int x = 0
         while x <= width-p2 {
            def int at = y*oy+x*ox
            def int bx = at+p*ox
            def int by = at+p*oy
            def int bd = by+p*ox
            def int left = _pair(load16(buf,at)&65535,load16(buf,by)&65535,small)
            def int right = _pair(load16(buf,bx)&65535,load16(buf,bd)&65535,small)
            def int top = _pair(left&65535,right&65535,small)
            def int bot = _pair((left>>16)&65535,(right>>16)&65535,small)
            store16(buf,top&65535,at)
            store16(buf,(top>>16)&65535,bx)
            store16(buf,bot&65535,by)
            store16(buf,(bot>>16)&65535,bd)
            x += p2
         }
         if (width & p) != 0 {
            def int at = y*oy+x*ox
            _edge(buf,at,at+p*oy,small)
         }
         y += p2
      }
      if (rows & p) != 0 {
         mut int x = 0
         while x <= width-p2 {
            def int at = y*oy+x*ox
            _edge(buf,at,at+p*ox,small)
            x += p2
         }
      }
      p = p >> 1
   }
}

fn decompress(any packed, int width, int rows, list channel_types) any {
   "Decodes one PIZ scanline block into ascending scanline/channel order, or returns zero."
   if !is_str(packed) || width <= 0 || width > 32768 || rows <= 0 || rows > 32 { return 0 }
   def int channels = channel_types.len
   if channels <= 0 || channels > 1024 { return 0 }
   mut int stride = 0
   mut int c = 0
   while c < channels {
      def int t = int(channel_types[c])
      if t < 0 || t > 2 { return 0 }
      stride += t == 1 ? 1 : 2
      c += 1
   }
   def int words = width*rows*stride
   def int bytes = words*2
   if bytes > 268435456 { return 0 }
   def int size = packed.len
   if size == bytes { return packed }
   if size < 8 || size > bytes { return 0 }
   def str s = packed
   def int first = _u16(s,0)
   def int last = _u16(s,2)
   if last >= 8192 { return 0 }
   def int bitmap_bytes = first <= last ? last-first+1 : 0
   def int hpos = 4+bitmap_bytes
   if hpos+4 > size { return 0 }
   def int hsize = _u32(s,hpos)
   if hsize != size-hpos-4 { return 0 }
   def lut = malloc(65536*2)
   def buf = malloc(bytes)
   defer {
      if lut { free(lut) }
      if buf { free(buf) }
   }
   if !lut || !buf { return 0 }
   store16(lut,0,0)
   mut int count = 1
   mut int i = 0
   while i < bitmap_bytes {
      def int b = load8(s,4+i)
      if b != 0 {
         mut int j = 0
         while j < 8 {
            def int value = (first+i)*8+j
            if value != 0 && (b & (1<<j)) != 0 {
               store16(lut,value,count*2)
               count += 1
            }
            j += 1
         }
      }
      i += 1
   }
   if !_huffman(s,hpos+4,hsize,buf,words) {
      return 0
   }
   mut int base = 0
   c = 0
   while c < channels {
      def int step = int(channel_types[c]) == 1 ? 1 : 2
      mut int j = 0
      while j < step {
         _wavelet(buf+base+j*2,width,rows,step,count <= 16384)
         j += 1
      }
      base += width*rows*step*2
      c += 1
   }
   def raw = malloc(bytes)
   if !raw { return 0 }
   mut int y = 0
   mut int dst = 0
   while y < rows {
      base = 0
      c = 0
      while c < channels {
         def int row_bytes = width*(int(channel_types[c]) == 1 ? 2 : 4)
         mut int x = 0
         while x < row_bytes {
            def int index = load16(buf,base+y*row_bytes+x)&65535
            if index >= count { free(raw) return 0 }
            store16(raw,load16(lut,index*2)&65535,dst)
            x += 2
            dst += 2
         }
         base += rows*row_bytes
         c += 1
      }
      y += 1
   }
   init_str(raw,bytes)
}
