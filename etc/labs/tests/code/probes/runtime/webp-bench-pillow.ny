;; Independent libwebp size and reconstruction report for webp-bench.ny.
;; Run webp-bench.ny first to generate the native output and RGBA inputs.
use core
use core.os (file_read, file_write, monotonic_ns)
use core.math.bin (bytes_to_str)

#link "webp"
extern "" {
   fn webp_encode_lossless_rgba(ptr rgba, i32 width, i32 height, i32 stride, ptr output) u64 as "WebPEncodeLosslessRGBA"
   fn webp_encode_rgba(ptr rgba, i32 width, i32 height, i32 stride, f32 quality, ptr output) u64 as "WebPEncodeRGBA"
   fn webp_decode_rgba(ptr data, u64 size, ptr output, u64 output_size, i32 stride) ptr as "WebPDecodeRGBAInto"
   fn webp_free(ptr data) i32 as "WebPFree"
}

fn read_file(str path) str {
   match file_read(path) {
      ok(data) -> data
      err(_) -> panic("cannot read "+path)
   }
}

fn decode(str encoded, int width, int height) str {
   def input=malloc(encoded.len)
   def output=malloc(width*height*4)
   assert(bool(input)&&bool(output),"WebP decode allocation")
   memcpy(input,encoded,encoded.len)
   assert(bool(webp_decode_rgba(input,encoded.len,output,width*height*4,width*4)),"libwebp decode")
   mut values=[]
   mut i=0
   while i<width*height*4 { values=values.append(load8(output,i)) i+=1 }
   def pixels=bytes_to_str(values)
   free(input)
   free(output)
   pixels
}

fn encode(str source, int width, int height, bool lossless) {
   def input=malloc(source.len)
   def output=malloc(8)
   assert(bool(input)&&bool(output),"WebP encode allocation")
   memcpy(input,source,source.len)
   store64_h(output,0,0)
   def start=monotonic_ns()
   mut size=0
   if lossless { size=int(webp_encode_lossless_rgba(input,width,height,width*4,output)) }
   else { size=int(webp_encode_rgba(input,width,height,width*4,80.0,output)) }
   def elapsed=monotonic_ns()-start
   def data=load64_h(output,0)
   assert(bool(data)&&size>=20,"libwebp encode failed")
   def copy=malloc(size)
   assert(bool(copy),"WebP output copy allocation")
   memcpy(copy,data,size)
   mut values=[]
   mut i=0
   while i<size { values=values.append(load8(copy,i)) i+=1 }
   def result=bytes_to_str(values)
   webp_free(data)
   free(input) free(output) free(copy)
   (result,elapsed)
}

fn mae(str source, str decoded) int {
   assert(source.len==decoded.len && source.len>0,"MAE buffer lengths")
   mut error=0
   mut i=0
   while i<source.len {
      error+=int(abs(int(load8(source,i))-int(load8(decoded,i))))
      i+=1
   }
   error
}

#main {
   def sizes=[[96,72],[320,240]]
   def kinds=["solid","gradient","photo","noise","stripes"]
   print("size/content codec native_bytes libwebp_bytes ratio native_MAE libwebp_MAE libwebp_encode_ms")
   mut si=0
   while si<sizes.len {
      def width=int(sizes[si][0])
      def height=int(sizes[si][1])
      mut ki=0
      while ki<kinds.len {
         def kind=to_str(kinds[ki])
         def stem="/tmp/ny-webp-bench-"+to_str(width)+"x"+to_str(height)+"-"+kind
         def source=read_file(stem+".rgba")
         assert(source.len==width*height*4,"RGBA source dimensions")
         def native_lossless=read_file(stem+"-lossless.webp")
         def native_lossy=read_file(stem+"-lossy.webp")
         def codecs=["VP8L","VP8"]
         mut ci=0
         while ci<codecs.len {
            def lossless=ci==0
            def native=lossless?native_lossless:native_lossy
            def encoded_result=encode(source,width,height,lossless)
            def external=encoded_result[0]
            def elapsed=int(encoded_result[1])
            def native_pixels=decode(native,width,height)
            def external_pixels=decode(external,width,height)
            def native_error=mae(source,native_pixels)
            def external_error=mae(source,external_pixels)
            def suffix=lossless?"lossless":"lossy"
            assert(file_write("/tmp/ny-webp-libwebp-"+to_str(width)+"x"+to_str(height)+"-"+kind+"-"+suffix+".webp",external),"write independent libwebp output")
            print(to_str(width),"x",to_str(height),"/",kind," ",to_str(codecs[ci])," ",native.len," ",external.len," ",float(native.len)/float(external.len)," ",float(native_error)/float(source.len)," ",float(external_error)/float(source.len)," ",float(elapsed)/1000000.0)
            ci+=1
         }
         ki+=1
      }
      si+=1
   }
}
