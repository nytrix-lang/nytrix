#!/bin/ny
;; Regenerate the small EXR decoder/render fixtures:
;;   ui-exr-hdr-ramp.exr  - 64 x 32 RGB HALF OpenEXR, PIZ compression
;;   ui-exr-hdr-ramp.rgba - expected display RGBA8 output
;;
;; Each eight-pixel-wide column holds one linear exposure level:
;; 0, 0.125, 0.25, 0.5, 1, 2, 4, 8. The four eight-pixel-high rows contain
;; the neutral, red, green and blue ramps respectively. Alpha is absent from
;; the source and must decode as one. OpenEXR stores channels in alphabetical
;; order, so the EXR channel list and PIZ planes are B, G, R.
;;
;; The paired .rgba is the documented display output,
;; floor((x / (1 + x)) ** (1 / 2.2) * 255 + 0.5), computed independently of
;; the EXR decoder. HDR decoding must retain the original HALF values,
;; including values above one.
;;
;; This generator is self-contained: it writes the OpenEXR header and PIZ
;; scanline chunk directly (value bitmap, 14-bit Haar wavelet transform and
;; reverse-canonical Huffman coding), then decodes its own output with the
;; native EXR reader before writing both files. Regeneration requires no
;; Python, OpenEXR or Imath modules.
;;
;; From the repository root:
;;   ny --run=aot -O2 etc/assets/images/tests/generate_hdr_ramp.ny
use core
use core.math (pow)
use core.os (file_write)
use core.math.parse.img.exr as exr

;; IEEE 754 binary16 encodings of the eight linear exposure levels above.
fn _half_levels() list {
   [0x0000,0x3000,0x3400,0x3800,0x3c00,0x4000,0x4400,0x4800]
}

fn _linear_levels() list {
   [0.0,0.125,0.25,0.5,1.0,2.0,4.0,8.0]
}

fn _attribute(any out,int at,str name,str kind,int count) int {
   mut i=0
   while i<name.len { store8(out,load8(name,i),at+i) i+=1 }
   def start=at+name.len+1
   i=0
   while i<kind.len { store8(out,load8(kind,i),start+i) i+=1 }
   def pos=start+kind.len+1
   store32(out,count,pos)
   pos+4
}

;; Forward of core.math.parse.data.piz._pair: (a,b) -> (floor((a+b)/2), a-b).
;; The fixture uses the lossless 14-bit mode; values stay within signed 16-bit.
fn _pair_encode(int a,int b,bool small) int {
   mut int l=0, h=0
   if small {
      def int a_signed=(a&32768)!=0 ? (a&65535)-65536 : a&65535
      def int b_signed=(b&32768)!=0 ? (b&65535)-65536 : b&65535
      def int sum=a_signed+b_signed
      l=(sum>=0 ? sum>>1 : -((1-sum)>>1))&65535
      h=(a_signed-b_signed)&65535
   } else {
      def int ao=(a+32768)&65535
      mut int m=(ao+b)>>1
      def int d=ao-b
      if d<0 { m=(m+32768)&65535 }
      l=m&65535
      h=d&65535
   }
   (l&65535)|((h&65535)<<16)
}

fn _edge_encode(ptr buf,int a,int b,bool small) {
   def int v=_pair_encode(load16(buf,a)&65535,load16(buf,b)&65535,small)
   store16(buf,v&65535,a)
   store16(buf,(v>>16)&65535,b)
}

;; Inverse of the wavelet transform applied by core.math.parse.data.piz.
;; `stride` is words per sample: 1 for HALF and 2 for FLOAT/UINT.
fn _wavelet_encode(ptr buf,int width,int rows,int stride,bool small) {
   def int n=width<rows ? width : rows
   def int ox=stride*2
   def int oy=width*ox
   mut int p=1
   mut int p2=2
   while p2<=n {
      mut int y=0
      while y<=rows-p2 {
         mut int x=0
         while x<=width-p2 {
            def int at=y*oy+x*ox
            def int bx=at+p*ox
            def int by=at+p*oy
            def int bd=by+p*ox
            def int top=_pair_encode(load16(buf,at)&65535,load16(buf,bx)&65535,small)
            def int bottom=_pair_encode(load16(buf,by)&65535,load16(buf,bd)&65535,small)
            def int left=_pair_encode(top&65535,bottom&65535,small)
            def int right=_pair_encode((top>>16)&65535,(bottom>>16)&65535,small)
            store16(buf,left&65535,at)
            store16(buf,(left>>16)&65535,by)
            store16(buf,right&65535,bx)
            store16(buf,(right>>16)&65535,bd)
            x+=p2
         }
         if (width&p)!=0 {
            def int at=y*oy+x*ox
            _edge_encode(buf,at,at+p*oy,small)
         }
         y+=p2
      }
      if (rows&p)!=0 {
         mut int x=0
         while x<=width-p2 {
            def int at=y*oy+x*ox
            _edge_encode(buf,at,at+p*ox,small)
            x+=p2
         }
      }
      p=p2
      p2=p2<<1
   }
}

fn _put_bits(ptr out,ptr state,int nbits,int value) {
   mut int pos=load64(state,0)
   mut int held=load64(state,16)
   mut int left=nbits
   while left>0 {
      def int space=8-held
      def int take=left<space ? left : space
      def int shift=left-take
      def int acc=((load64(state,8)<<take)|((value>>shift)&((1<<take)-1)))&255
      store64(state,acc,8)
      held+=take
      left-=take
      if held==8 {
         store8(out,load64(state,8)&255,pos)
         pos+=1
         store64(state,0,8)
         held=0
      }
   }
   store64(state,pos,0)
   store64(state,held,16)
   store64(state,load64(state,24)+nbits,24)
}

fn _flush_bits(ptr out,ptr state) {
   def int held=load64(state,16)
   if held>0 {
      def int pos=load64(state,0)
      store8(out,(load64(state,8)<<(8-held))&255,pos)
      store64(state,pos+1,0)
   }
   store64(state,0,8)
   store64(state,0,16)
}

fn _emit_code(ptr out,ptr state,ptr lens,ptr codes,int symbol) {
   _put_bits(out,state,load8(lens,symbol),load64(codes,symbol*8))
}

;; A run of `repeats` extra copies after one explicit symbol, matching
;; OpenEXR's hufEncode/sendCode threshold and the decoder's escape symbol.
fn _send_run(ptr out,ptr state,ptr lens,ptr codes,int symbol,int repeats,int run_symbol) {
   def int slen=load8(lens,symbol)
   def int rlen=load8(lens,run_symbol)
   if slen+rlen+8<slen*repeats {
      _emit_code(out,state,lens,codes,symbol)
      _emit_code(out,state,lens,codes,run_symbol)
      _put_bits(out,state,8,repeats)
   } else {
      mut int i=0
      while i<=repeats {
         _emit_code(out,state,lens,codes,symbol)
         i+=1
      }
   }
}

fn _huffman_encode(ptr words,int count) str {
   ;; Frequencies for all 16-bit symbols, plus a pseudo-symbol at iM for
   ;; OpenEXR's repeat marker and one spare slot at index 65536.
   def ptr freq=zalloc(65537*4)
   def ptr lens=zalloc(65537)
   def ptr hlink=malloc(65537*4)
   def ptr active=malloc(65537*4)
   def ptr codes=zalloc(65537*8)
   def int output_capacity=20+65537+count*8+64
   def ptr raw=malloc(output_capacity)
   def ptr state=zalloc(32)
   assert(freq && lens && hlink && active && codes && raw && state,"Huffman allocation")

   mut int i=0
   while i<count {
      def int symbol=load16(words,i*2)&65535
      store32(freq,load32(freq,symbol*4)+1,symbol*4)
      i+=1
   }
   mut int im=0
   while im<65536 && load32(freq,im*4)==0 { im+=1 }
   assert(im<65536,"Huffman input has no symbols")
   mut int iM=65535
   while iM>=0 && load32(freq,iM*4)==0 { iM-=1 }
   iM+=1
   assert(iM<=65536,"Huffman symbol range")
   store32(freq,1,iM*4)

   mut int active_count=0
   i=im
   while i<=iM {
      store32(hlink,i,i*4)
      if load32(freq,i*4)>0 {
         store32(active,i,active_count*4)
         active_count+=1
      }
      i+=1
   }

   ;; OpenEXR builds code lengths with a priority queue ordered by
   ;; (frequency, symbol index). The merged node keeps the second-smallest
   ;; index, and linked lists propagate one bit of depth to all descendants.
   while active_count>1 {
      mut int first_pos=0
      mut int first_id=load32(active,0)
      mut int k=1
      while k<active_count {
         def int id=load32(active,k*4)
         def int f=load32(freq,id*4)
         def int ff=load32(freq,first_id*4)
         if f<ff || (f==ff && id<first_id) {
            first_pos=k
            first_id=id
         }
         k+=1
      }
      active_count-=1
      store32(active,load32(active,active_count*4),first_pos*4)

      mut int second_pos=0
      mut int second_id=load32(active,0)
      k=1
      while k<active_count {
         def int id=load32(active,k*4)
         def int f=load32(freq,id*4)
         def int ff=load32(freq,second_id*4)
         if f<ff || (f==ff && id<second_id) {
            second_pos=k
            second_id=id
         }
         k+=1
      }
      active_count-=1
      store32(active,load32(active,active_count*4),second_pos*4)

      store32(freq,load32(freq,second_id*4)+load32(freq,first_id*4),second_id*4)
      mut int j=second_id
      while true {
         store8(lens,load8(lens,j)+1,j)
         if load32(hlink,j*4)==j {
            store32(hlink,first_id,j*4)
            break
         }
         j=load32(hlink,j*4)
      }
      j=first_id
      while true {
         store8(lens,load8(lens,j)+1,j)
         if load32(hlink,j*4)==j { break }
         j=load32(hlink,j*4)
      }
      store32(active,second_id,active_count*4)
      active_count+=1
   }

   ;; Reverse-canonical codes: shorter codes sort above longer codes.
   def ptr counts=zalloc(64*8)
   def ptr base=zalloc(64*8)
   assert(counts && base,"Huffman canonical allocation")
   i=im
   while i<=iM {
      def int len=load8(lens,i)
      assert(len<=58,"Huffman code length exceeds 58 bits")
      if len>0 { store64(counts,load64(counts,len*8)+1,len*8) }
      i+=1
   }
   mut int code=0
   mut int len=58
   while len>=1 {
      store64(base,code,len*8)
      code=(code+load64(counts,len*8))>>1
      len-=1
   }
   i=im
   while i<=iM {
      def int len=load8(lens,i)
      if len>0 {
         def int first=load64(base,len*8)
         store64(codes,first,i*8)
         store64(base,first+1,len*8)
      }
      i+=1
   }

   ;; hufPackEncTable, starting after the 20-byte Huffman header.
   store64(state,20,0)
   i=im
   while i<=iM {
      def int len=load8(lens,i)
      if len==0 {
         mut int zerun=1
         while i<iM && zerun<261 {
            if load8(lens,i+1)>0 { break }
            i+=1
            zerun+=1
         }
         if zerun>=2 {
            if zerun>=6 {
               _put_bits(raw,state,6,63)
               _put_bits(raw,state,8,zerun-6)
            } else {
               _put_bits(raw,state,6,59+zerun-2)
            }
            i+=1
            continue
         }
      }
      _put_bits(raw,state,6,len)
      i+=1
   }
   _flush_bits(raw,state)
   def int table_len=load64(state,0)-20

   ;; hufEncode over the transformed words, with run-length escapes.
   store64(state,0,8)
   store64(state,0,16)
   store64(state,0,24)
   mut int previous=load16(words,0)&65535
   mut int repeats=0
   i=1
   while i<count {
      def int symbol=load16(words,i*2)&65535
      if previous==symbol && repeats<255 {
         repeats+=1
      } else {
         _send_run(raw,state,lens,codes,previous,repeats,iM)
         repeats=0
      }
      previous=symbol
      i+=1
   }
   _send_run(raw,state,lens,codes,previous,repeats,iM)
   def int nbits=load64(state,24)
   _flush_bits(raw,state)
   def int total=load64(state,0)

   store32(raw,im,0)
   store32(raw,iM,4)
   store32(raw,table_len,8)
   store32(raw,nbits,12)
   store32(raw,0,16)

   free(freq)
   free(lens)
   free(hlink)
   free(active)
   free(codes)
   free(counts)
   free(base)
   free(state)
   init_str(raw,total)
}

fn _write_exr_header(str out) int {
   store32(out,0x01312f76,0)
   store32(out,2,4)
   mut int pos=_attribute(out,8,"channels","chlist",55)
   for channel in [66,71,82] {
      store8(out,channel,pos)
      store32(out,1,pos+2)
      store32(out,1,pos+10)
      store32(out,1,pos+14)
      pos+=18
   }
   pos=_attribute(out,pos+1,"compression","compression",1)
   store8(out,4,pos)
   pos+=1
   for name in ["dataWindow","displayWindow"] {
      pos=_attribute(out,pos,name,"box2i",16)
      store32(out,63,pos+8)
      store32(out,31,pos+12)
      pos+=16
   }
   pos=_attribute(out,pos,"lineOrder","lineOrder",1)
   store8(out,0,pos)
   pos+=1
   pos=_attribute(out,pos,"pixelAspectRatio","float",4)
   store32(out,0x3f800000,pos)
   pos=_attribute(out,pos+4,"screenWindowCenter","v2f",8)+8
   pos=_attribute(out,pos,"screenWindowWidth","float",4)
   store32(out,0x3f800000,pos)
   assert(pos+5==313,"OpenEXR header layout changed")
   313
}

fn generate() {
   def int width=64
   def int height=32
   def int pixels=width*height
   def int words=pixels*3
   def list halves=_half_levels()
   def list levels=_linear_levels()

   ;; Build channel-planar HALF samples in OpenEXR's B, G, R order.
   def ptr plane=malloc(words*2)
   assert(plane,"HDR ramp allocation")
   mut int channel=0
   while channel<3 {
      def int active_row=channel==2 ? 1 : (channel==1 ? 2 : 3)
      mut int y=0
      while y<height {
         def int row=y>>3
         mut int x=0
         while x<width {
            def int level=x>>3
            def int value=(row==0 || row==active_row) ? int(halves[level]) : 0
            store16(plane,value,(channel*pixels+y*width+x)*2)
            x+=1
         }
         y+=1
      }
      channel+=1
   }

   ;; Build the PIZ value bitmap and index map (index 0 is value zero).
   mut int min_nonzero=65536
   mut int max_nonzero=0
   mut int i=0
   while i<words {
      def int value=load16(plane,i*2)&65535
      if value!=0 {
         if value<min_nonzero { min_nonzero=value }
         if value>max_nonzero { max_nonzero=value }
      }
      i+=1
   }
   assert(min_nonzero<=max_nonzero,"HDR ramp has no nonzero values")
   def int first=min_nonzero>>3
   def int last=max_nonzero>>3
   def int bitmap_len=last-first+1
   def ptr bitmap=zalloc(bitmap_len)
   assert(bitmap,"PIZ bitmap allocation")
   i=0
   while i<words {
      def int value=load16(plane,i*2)&65535
      if value!=0 {
         def int at=(value>>3)-first
         store8(bitmap,load8(bitmap,at)|(1<<(value&7)),at)
      }
      i+=1
   }
   def ptr index_of=zalloc(65536*2)
   assert(index_of,"PIZ index allocation")
   mut int lut_count=1
   mut int byte_index=0
   while byte_index<bitmap_len {
      def int bits=load8(bitmap,byte_index)
      if bits!=0 {
         mut int bit=0
         while bit<8 {
            def int value=(first+byte_index)*8+bit
            if value!=0 && (bits&(1<<bit))!=0 {
               store16(index_of,lut_count,value*2)
               lut_count+=1
            }
            bit+=1
         }
      }
      byte_index+=1
   }
   assert(lut_count<=65536,"PIZ lookup table overflow")
   i=0
   while i<words {
      def int value=load16(plane,i*2)&65535
      store16(plane,load16(index_of,value*2)&65535,i*2)
      i+=1
   }
   free(index_of)

   ;; Transform each channel plane, then Huffman-code the whole block.
   def bool small=lut_count<=16384
   mut int channel_offset=0
   while channel_offset<3 {
      _wavelet_encode(plane+channel_offset*pixels*2,width,height,1,small)
      channel_offset+=1
   }
   def str huffman=_huffman_encode(plane,words)
   free(plane)

   ;; PIZ chunk: first/last bitmap byte, bitmap, Huffman byte length, data.
   def int hpos=4+bitmap_len
   def int piz_size=hpos+4+huffman.len
   def ptr piz_raw=malloc(piz_size)
   assert(piz_raw,"PIZ chunk allocation")
   store16(piz_raw,first,0)
   store16(piz_raw,last,2)
   memcpy(piz_raw+4,bitmap,bitmap_len)
   store32(piz_raw,huffman.len,hpos)
   memcpy(ptr_add(piz_raw,hpos+4),huffman,huffman.len)
   free(bitmap)

   ;; Minimal OpenEXR: 313-byte header, one 64-bit chunk offset, one scanline
   ;; chunk (PIZ compresses 32 rows per block), then the packed PIZ block.
   def int header_size=313
   def int chunk_offset=header_size+8
   def int data_size=chunk_offset+8+piz_size
   def ptr exr_raw=malloc(data_size)
   assert(exr_raw,"EXR output allocation")
   def str exr_bytes=init_str(exr_raw,data_size)
   memset(exr_bytes,0,header_size)
   _write_exr_header(exr_bytes)
   store64(exr_bytes,chunk_offset,header_size)
   store32(exr_bytes,0,chunk_offset)
   store32(exr_bytes,piz_size,chunk_offset+4)
   memcpy(ptr_add(exr_raw,chunk_offset+8),piz_raw,piz_size)
   free(piz_raw)

   ;; Expected display output, independent of the EXR decoder.
   def ptr rgba_raw=malloc(pixels*4)
   assert(rgba_raw,"RGBA output allocation")
   def str rgba=init_str(rgba_raw,pixels*4)
   def ptr display=malloc(8)
   assert(display,"Display LUT allocation")
   mut int li=0
   while li<8 {
      def f64 level=float(levels[li])
      def f64 mapped=float(pow(level/(1.0+level),1.0/2.2))
      def int byte=int(mapped*255.0+0.5)
      store8(display,byte,li)
      li+=1
   }
   mut int y=0
   while y<height {
      def int row=y>>3
      mut int x=0
      while x<width {
         def int level=x>>3
         def int value=load8(display,level)
         def int at=(y*width+x)*4
         store8(rgba,row==0 || row==1 ? value : 0,at)
         store8(rgba,row==0 || row==2 ? value : 0,at+1)
         store8(rgba,row==0 || row==3 ? value : 0,at+2)
         store8(rgba,255,at+3)
         x+=1
      }
      y+=1
   }
   free(display)

   ;; Validate the generated PIZ stream with the runtime decoder.
   def decoded=exr.decode_bytes(exr_bytes,".exr")
   assert(is_dict(decoded),"Generated EXR does not decode: "+exr.last_error())
   def decoded_data=decoded.get("data",0)
   assert(is_str(decoded_data) && decoded_data.len==rgba.len &&
      memcmp(decoded_data,rgba,rgba.len)==0,
      "Generated EXR display output differs from the expected ramp")
   def hdr=exr.decode_bytes(exr_bytes,".exr",true)
   assert(is_dict(hdr) && bool(hdr.get("linear_hdr",false)),
      "Generated EXR does not decode in linear HDR mode: "+exr.last_error())

   def exr_path="etc/assets/images/tests/ui-exr-hdr-ramp.exr"
   def rgba_path="etc/assets/images/tests/ui-exr-hdr-ramp.rgba"
   def exr_write=file_write(exr_path,exr_bytes)
   assert(is_ok(exr_write) && unwrap(exr_write)==exr_bytes.len,"Cannot write "+exr_path)
   def rgba_write=file_write(rgba_path,rgba)
   assert(is_ok(rgba_write) && unwrap(rgba_write)==rgba.len,"Cannot write "+rgba_path)
   print(exr_path+": "+to_str(width)+"x"+to_str(height)+" RGB HALF PIZ ("+to_str(exr_bytes.len)+" bytes)")
   print(rgba_path+": "+to_str(width)+"x"+to_str(height)+" RGBA8 display ramp")
}

generate()
