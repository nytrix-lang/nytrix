;; OpenEXR v2, increasing scanlines with three planar FLOAT channels in BGR
;; name order. Linear values are not clamped to the display range.
module core.os.render.viewer.graphics.trace.output(encode_exr,encode_png,save)
use core
use core.os (file_write)
use core.math.parse.img.png as png
use core.math.physics.bvh (read_f)
use core.os.render.viewer.graphics.trace.buckets as bucket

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

fn encode_exr(ptr job) any {
   if !job { return 0 }
   def w,h=int(read_f(job,6)),int(read_f(job,7))
   def row=8+w*12
   def header=313
   def size=header+8*h+row*h
   def raw=malloc(size+32)
   if !raw { return 0 }
   def out=init_str(raw,size)
   memset(out,0,header+8*h)
   store32(out,0x01312f76,0) store32(out,2,4)
   mut pos=_attribute(out,8,"channels","chlist",55)
   for ch in [66,71,82] {
      store8(out,ch,pos) store32(out,2,pos+2)
      store32(out,1,pos+10) store32(out,1,pos+14)
      pos+=18
   }
   pos=_attribute(out,pos+1,"compression","compression",1)+1
   for name in ["dataWindow","displayWindow"] {
      pos=_attribute(out,pos,name,"box2i",16)
      store32(out,w-1,pos+8) store32(out,h-1,pos+12)
      pos+=16
   }
   pos=_attribute(out,pos,"lineOrder","lineOrder",1)+1
   pos=_attribute(out,pos,"pixelAspectRatio","float",4)
   store32(out,0x3f800000,pos)
   pos=_attribute(out,pos+4,"screenWindowCenter","v2f",8)+8
   pos=_attribute(out,pos,"screenWindowWidth","float",4)
   store32(out,0x3f800000,pos)
   if pos+5!=header { free(out) return 0 }
   def linear=bucket.output_linear(job)
   mut y=0
   while y<h {
      def base=header+8*h+row*y
      store32(out,base,header+8*y)
      store32(out,y,base) store32(out,12*w,base+4)
      mut x=0
      while x<w {
         def i=4*(y*w+x)
         store32_f32(out,read_f(linear,i+2),base+8+4*x)
         store32_f32(out,read_f(linear,i+1),base+8+4*(w+x))
         store32_f32(out,read_f(linear,i),base+8+4*(2*w+x))
         x+=1
      }
      y+=1
   }
   out
}

fn encode_png(ptr job) any {
   if !job { return 0 }
   def w,h=int(read_f(job,6)),int(read_f(job,7))
   def raw=malloc(4*w*h+32)
   if !raw { return 0 }
   def data=init_str(raw,4*w*h)
   memcpy(data,bucket.pixels(job),4*w*h)
   def result=png.encode({"width":w,"height":h,"channels":4,"data":data})
   free(data)
   result
}

fn save(ptr job,str path,bool hdr) bool {
   if !job || !bucket.finished(job) { return false }
   def data=hdr ? encode_exr(job) : encode_png(job)
   if !data { return false }
   def result=file_write(path,data)
   is_ok(result) && unwrap(result)==data.len
}
