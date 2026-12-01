use core
use core.os (file_write)
use core.math.parse.img.webp as webp

fn make_image(int w,int h,int kind) str {
   def raw=malloc(w*h*4+32)
   def pixels=init_str(raw,w*h*4)
   mut state=0x12345678+kind*7919+w*17+h
   mut y=0
   while y<h {
      mut x=0
      while x<w {
         mut r=0
         mut g=0
         mut b=0
         if kind==0 {
            r=64 g=128 b=192
         } elif kind==1 {
            r=(x*255)/(w-1) g=(y*255)/(h-1) b=((x+y)*255)/(w+h-2)
         } elif kind==2 {
            r=(x*3+y*5+((x*y)>>4))&255
            g=(x*7+y*2+((x*y)>>3))&255
            b=(x*2+y*9+((x*y)>>5))&255
         } elif kind==3 {
            state=(state*1664525+1013904223)&0xffffffff
            r=state>>24 g=(state>>16)&255 b=(state>>8)&255
         } else {
            def stripe=(x>>3)&1
            r=stripe?230:20 g=((y>>2)&1)?190:40 b=((x+y)>>3)&1?220:30
         }
         def i=(y*w+x)*4
         store8(pixels,r,i) store8(pixels,g,i+1) store8(pixels,b,i+2) store8(pixels,255,i+3)
         x+=1
      }
      y+=1
   }
   pixels
}

#main {
   def sizes=[[96,72],[320,240]]
   def names=["solid","gradient","photo","noise","stripes"]
   mut si=0
   while si<sizes.len {
      def w=int(sizes[si][0])
      def h=int(sizes[si][1])
      mut kind=0
      while kind<names.len {
         def pixels=make_image(w,h,kind)
         def img={"data":pixels,"width":w,"height":h,"channels":4}
         def stem="/tmp/ny-webp-bench-"+to_str(w)+"x"+to_str(h)+"-"+names[kind]
         assert(file_write(stem+".rgba",pixels),"write WebP benchmark source")
         def lossless=webp.encode(img)
         assert(is_str(lossless),"native VP8L benchmark encode")
         assert(file_write(stem+"-lossless.webp",lossless),"write native VP8L benchmark output")
         def lossy=webp.encode_lossy(img,80)
         assert(is_str(lossy),"native VP8 benchmark encode")
         assert(file_write(stem+"-lossy.webp",lossy),"write native VP8 benchmark output")
         kind+=1
      }
      si+=1
   }
   print("WEBP-BENCH-FIXTURES-WRITTEN")
}
