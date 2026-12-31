;; Bounded native Radiance RGBE display decoder for asset previews.
;; Standard Y-major scanlines, modern channel RLE and legacy raw/run encoding.
;; Produces tone-mapped RGBA8 from stored radiance, not linear HDR texture data.
module core.os.render.viewer.apps.files.preview.rgbe(decode, input_limit)
use core
use core.math (min,pow)
use core.os.atomic as atom
use core.str as str

def input_limit=16777216
def pixel_limit=16777216
def header_limit=65536

fn _line_end(str data,int start) int {
   mut p=start
   def end=min(data.len,header_limit)
   while p<end && p-start<=4096 {
      if load8(data,p)==10 { return p }
      p+=1
   }
   -1
}

fn _line(str data,int start,int end) str {
   def last=end>start && load8(data,end-1)==13 ? end-1 : end
   str._substr(data,start,last)
}

fn _extent(str token) int {
   if token.len<1 || token.len>5 { return 0 }
   mut value=0
   mut i=0
   while i<token.len {
      def c=load8(token,i)-48
      if c<0 || c>9 { return 0 }
      value=value*10+c
      i+=1
   }
   value<=32768 ? value : 0
}

fn _header(str data,ptr stop) dict {
   if data.len<16 || data.len>input_limit { return {} }
   def first=_line_end(data,0)
   if first<0 { return {} }
   def signature=_line(data,0,first)
   if signature!="#?RADIANCE" && signature!="#?RGBE" { return {} }
   mut p=first+1
   mut have_format=false
   while p<header_limit && p<data.len {
      if stop && atom.atomic_load(stop)!=0 { return {} }
      def end=_line_end(data,p)
      if end<0 { return {} }
      def line=_line(data,p,end)
      p=end+1
      if line.len==0 {
         if !have_format { return {} }
         def last=_line_end(data,p)
         if last<0 { return {} }
         def size=_line(data,p,last)
         mut list fields=[]
         for part in str.split(str.str_replace(size,"\t"," ")," ") {
            if part.len>0 { fields=fields.append(part) }
         }
         if fields.len!=4 { return {} }
         def y=to_str(fields[0]),x=to_str(fields[2])
         if (y!="-Y" && y!="+Y") || (x!="+X" && x!="-X") { return {} }
         def h=_extent(to_str(fields[1]))
         def w=_extent(to_str(fields[3]))
         if w<=0 || h<=0 || w>pixel_limit/h || last+1>=data.len { return {} }
         return {"width":w,"height":h,"offset":last+1,"flip_x":x=="-X","flip_y":y=="+Y"}
      }
      if str.startswith(line,"FORMAT=") {
         if have_format || line!="FORMAT=32-bit_rle_rgbe" { return {} }
         have_format=true
      }
   }
   {}
}

fn _modern(str data,int p,int w) bool {
   w>=8 && w<=32767 && data.len-p>=4 && load8(data,p)==2 && load8(data,p+1)==2 && (load8(data,p+2)&128)==0
}

fn _rle_row(str data,int start,int w,ptr row) int {
   if load8(data,start+2)*256+load8(data,start+3)!=w { return -1 }
   mut p=start+4
   mut channel=0
   while channel<4 {
      mut x=0
      while x<w {
         if p>=data.len { return -1 }
         def token=load8(data,p)
         p+=1
         def run=token>128
         def n=run ? token-128 : token
         if n<=0 || n>w-x { return -1 }
         def dst=ptr_add(row,channel*w+x)
         if run {
            if p>=data.len { return -1 }
            memset(dst,load8(data,p),n)
            p+=1
         } else {
            if n>data.len-p { return -1 }
            memcpy(dst,ptr_add(data,p),n)
            p+=n
         }
         x+=n
      }
      channel+=1
   }
   p
}

fn _legacy_row(str data,int start,int w,ptr row) int {
   mut p=start
   mut x=0
   mut shift=0
   mut previous=0
   while x<w {
      if data.len-p<4 { return -1 }
      def c=load32(data,p)
      p+=4
      if (c&0xffffff)==0x010101 {
         ;; Old RGBE uses consecutive (1,1,1,N) packets as little-endian
         ;; repeat counts of the last pixel. Never repeat across a row.
         if x<=0 || shift>16 { return -1 }
         def n=((c>>24)&255)<<shift
         if n>w-x { return -1 }
         mut j=0
         while j<n {
            store32(row,previous,(x+j)*4)
            j+=1
         }
         x+=n
         shift+=8
      } else {
         previous=c
         store32(row,c,x*4)
         x+=1
         shift=0
      }
   }
   p
}

fn _display_lut(ptr table,ptr stop) bool {
   ;; Compute at most 65536 tone-map entries, rather than doing a power
   ;; operation per color component of an arbitrarily compressed image.
   memset(table,0,256)
   mut e=1
   while e<=255 {
      if stop && atom.atomic_load(stop)!=0 { return false }
      def scale=pow(2.0,float(e-136))
      mut m=0
      while m<=255 {
         def linear=float(m)*scale
         def mapped=pow(linear/(1.0+linear),1.0/2.2)
         store8(table,int(mapped*255.0+0.5),e*256+m)
         m+=1
      }
      e+=1
   }
   true
}

fn _paint_row(ptr row,ptr pixels,ptr table,int w,int y,bool planar,bool flip_x) {
   mut x=0
   while x<w {
      def r=load8(row,planar ? x : x*4)
      def g=load8(row,planar ? w+x : x*4+1)
      def b=load8(row,planar ? w*2+x : x*4+2)
      def e=load8(row,planar ? w*3+x : x*4+3)*256
      def target=(y*w+(flip_x ? w-1-x : x))*4
      def rgba=0xff000000|load8(table,e+r)|(load8(table,e+g)<<8)|(load8(table,e+b)<<16)
      store32(pixels,rgba,target)
      x+=1
   }
}

fn decode(str data,ptr stop=0) any {
   "Decodes a bounded Y-major Radiance RGBE stream into tone-mapped RGBA8."
   def header=_header(data,stop)
   if header.len==0 { return 0 }
   def w=int(header["width"]),h=int(header["height"])
   def fx=bool(header["flip_x"]),fy=bool(header["flip_y"])
   mut p=int(header["offset"])
   def n=w*h*4
   def ptr row=malloc(w*4)
   if !row { return 0 }
   defer { free(row) }
   def ptr table=malloc(65536)
   if !table { return 0 }
   defer { free(table) }
   if !_display_lut(table,stop) { return 0 }
   mut ptr pixels=malloc(n+32)
   if !pixels { return 0 }
   defer { if pixels { free(pixels) } }
   mut y=0
   while y<h {
      if stop && atom.atomic_load(stop)!=0 { return 0 }
      def planar=_modern(data,p,w)
      p=planar ? _rle_row(data,p,w,row) : _legacy_row(data,p,w,row)
      if p<0 { return 0 }
      _paint_row(row,pixels,table,w,fy ? h-1-y : y,planar,fx)
      y+=1
   }
   if p!=data.len { return 0 }
   def rgba=init_str(pixels,n)
   if !rgba { return 0 }
   pixels=0
   {"data":rgba,"width":w,"height":h,"channels":4,"source_format":"hdr"}
}
