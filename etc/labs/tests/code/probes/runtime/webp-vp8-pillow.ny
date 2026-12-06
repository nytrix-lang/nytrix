;; Independent libwebp VP8 decoder comparison for native WebP encoder output.
;; Run webp-encode.ny first, then execute this file. Requires libwebp.
use core
use core.os (file_read, list_dir)
use core.os.ffi as ffi
use core.math.bin (bytes_to_str)

#link "webp"
extern "" { fn webp_decode_rgba(ptr data, u64 size, ptr output, u64 output_size, i32 stride) ptr as "WebPDecodeRGBAInto" }

use core.str (startswith, endswith, split)

fn decode(any lib, str path, int width, int height) str {
   def encoded=unwrap(file_read(path))
   def output=malloc(width*height*4)
   def input=malloc(encoded.len)
   assert(bool(output) && bool(input),"allocation failed")
   mut k=0
   while k<encoded.len { store8(input,load8(encoded,k),k) k+=1 }
   def decoded=webp_decode_rgba(input,encoded.len,output,width*height*4,width*4)
   assert(bool(decoded),"independent libwebp decode failed: "+path)
   mut values=[]
   mut i=0
   while i<width*height*4 { values=values.append(load8(output,i)) i+=1 }
   free(input)
   free(output)
   bytes_to_str(values)
}

fn compare(any lib, str prefix, bool rgb) dict {
   def entries=list_dir("/tmp")
   mut count=0
   mut sums={"0":0,"35":0,"70":0,"100":0}
   mut counts={"0":0,"35":0,"70":0,"100":0}
   mut i=0
   while i<entries.len {
      def name=to_str(entries[i])
      if startswith(name,prefix) && endswith(name,".webp") && (rgb || !startswith(name,"ny-vp8-expanded-rgb-")) {
         def str stem=to_str(slice(name,0,name.len-5,1))
         def tail=slice(stem,prefix.len,stem.len,1)
         def parts=split(tail,"-")
         assert(parts.len==2,"invalid fixture name: "+name)
         def dims=split(to_str(parts[0]),"x")
         assert(dims.len==2,"invalid fixture dimensions")
         def width=atoi(to_str(dims[0]))
         def height=atoi(to_str(dims[1]))
         def quality=atoi(to_str(parts[1]))
         assert(width>0 && height>0,"invalid fixture size")
         def source=unwrap(file_read("/tmp/"+stem+(rgb ? ".rgb" : ".rgba")))
         def native=unwrap(file_read("/tmp/"+stem+".native"))
         def decoded=decode(lib,"/tmp/"+name,width,height)
         assert(native.len==width*height*4 && decoded.len==native.len,"decoded dimensions")
         assert(source.len==width*height*(rgb ? 3 : 4),"source dimensions")
         mut int error=0
         mut j=0
         while j<native.len {
            def pixel=j/4
            def channel=j%4
            def actual=load8(decoded,j)
            def expected=load8(native,j)
            assert(int(abs(actual-expected))<=1,"independent decode differs: "+name)
            if channel==3 {
               def alpha=rgb ? 255 : load8(source,pixel*4+3)
               assert(actual==alpha && expected==alpha,"alpha mismatch: "+name)
            } elif !rgb {
               error+=int(abs(actual-load8(source,pixel*4+channel)))
            }
            j+=1
         }
         if !rgb {
            def label=to_str(quality)
            assert(counts.contains(label),"unexpected fixture quality")
            sums[label]=int(sums[label])+(error*1000000)/(width*height*3)
            counts[label]=int(counts[label])+1
         }
         count+=1
      }
      i+=1
   }
   assert(count==32,"expected 32 fixtures for "+prefix+", got "+to_str(count))
   if !rgb {
      def qualities=["0","35","70","100"]
      mut q=0
      while q<qualities.len {
         def label=to_str(qualities[q])
         assert(int(counts[label])==8,"expected eight fixtures per quality")
         print("libwebp VP8 matrix quality=",label," mean RGB MAE=",float(int(sums[label]))/float(int(counts[label])*1000000))
         q+=1
      }
      assert(int(sums["100"])<=int(sums["0"]),"quality 100 should reconstruct closer than quality 0")
   }
   {"count":count}
}

#main {
   def lib=ffi.dlopen("libwebp.so",ffi.RTLD_NOW())
   assert(bool(lib),"external libwebp required")
   def files=["/tmp/ny-webp-vp8-lossy.webp","/tmp/ny-webp-vp8-rgb.webp"]
   mut i=0
   while i<files.len {
      def path=to_str(files[i])
      def encoded=unwrap(file_read(path))
      assert(encoded.len>=16 && to_str(slice(encoded,12,16,1))=="VP8 ","expected lossy VP8")
      def decoded=decode(lib,path,1,1)
      assert(decoded.len==4 && load8(decoded,0)==130 && load8(decoded,1)==130 && load8(decoded,2)==130 && load8(decoded,3)==255,"one-pixel VP8 oracle")
      i+=1
   }
   def rgba=compare(lib,"ny-vp8-expanded-",false)
   def rgb=compare(lib,"ny-vp8-expanded-rgb-",true)
   print("libwebp independently decoded ",rgba["count"]," RGBA and ",rgb["count"]," RGB VP8 fixtures; alpha exact and maximum delta <= 1")
}
