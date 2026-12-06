;; Independent libwebp VP8 RGB/RGBA fixture generator.
;; Replaces the Pillow reference generator with direct, versioned libwebp calls.
use core
use core.os (file_write)

#link "webp"
extern "" {
   fn webp_encode_rgb(ptr rgb, i32 width, i32 height, i32 stride, f32 quality, ptr output) u64 as "WebPEncodeRGB"
   fn webp_encode_rgba(ptr rgba, i32 width, i32 height, i32 stride, f32 quality, ptr output) u64 as "WebPEncodeRGBA"
   fn webp_decode_rgba(ptr data, u64 size, ptr output, u64 output_size, i32 stride) ptr as "WebPDecodeRGBAInto"
   fn webp_get_info(ptr data, u64 size, ptr width, ptr height) i32 as "WebPGetInfo"
   fn webp_free(ptr data) i32 as "WebPFree"
}

;; CPython's integer-seeded MT19937 initialization and getrandbits(9), used by
;; random.Random(seed).randrange(256). This keeps the original fixture bytes.
fn mt_seed(ptr mt, int seed) {
   mut i=0
   while i<624 { store32(mt,0,i*4) i+=1 }
   store32(mt,19650218,0)
   i=1
   while i<624 {
      def prev=load32(mt,(i-1)*4)
      store32(mt,(1812433253*(prev^(prev>>30))+i)&0xffffffff,i*4)
      i+=1
   }
   ;; init_by_array with the one-word positive Python integer seed.
   mut j=0
   i=1
   mut k=624
   while k>0 {
      def prev=load32(mt,(i-1)*4)
      def cur=load32(mt,i*4)
      store32(mt,((cur^((prev^(prev>>30))*1664525))+seed+j)&0xffffffff,i*4)
      i+=1 j+=1 k-=1
      if i>=624 { store32(mt,load32(mt,623*4),0) i=1 }
      if j>=1 { j=0 }
   }
   k=623
   while k>0 {
      def prev=load32(mt,(i-1)*4)
      def cur=load32(mt,i*4)
      store32(mt,((cur^((prev^(prev>>30))*1566083941))-i)&0xffffffff,i*4)
      i+=1 k-=1
      if i>=624 { store32(mt,load32(mt,623*4),0) i=1 }
   }
   store32(mt,0x80000000,0)
}

fn mt_word(ptr mt, ptr index) int {
   mut i=load32(index,0)
   if i>=624 {
      mut k=0
      while k<624 {
         def y=(load32(mt,k*4)&0x80000000)|(load32(mt,((k+1)%624)*4)&0x7fffffff)
         store32(mt,load32(mt,((k+397)%624)*4)^(y>>1)^((y&1)!=0?0x9908b0df:0),k*4)
         k+=1
      }
      i=0
   }
   mut y=load32(mt,i*4)
   i+=1 store32(index,i,0)
   y^=y>>11
   y^=(y<<7)&0x9d2c5680
   y^=(y<<15)&0xefc60000
   y^=y>>18
   y
}

fn mt_byte(ptr mt, ptr index) int {
   mut value=0
   mut found=false
   while !found {
      def candidate=mt_word(mt,index)>>23
      if candidate<256 { value=candidate found=true }
   }
   value
}

fn encode(str stem, int width, int height, ptr pixels, bool rgba, int quality) {
   def output=malloc(8)
   assert(bool(output),"WebP output pointer allocation")
   store64_h(output,0,0)
   mut size=0
   if rgba { size=int(webp_encode_rgba(pixels,width,height,width*4,float(quality),output)) }
   else { size=int(webp_encode_rgb(pixels,width,height,width*3,float(quality),output)) }
   def data=load64_h(output,0)
   assert(bool(data)&&size>=20,"WebP writer output")
   mut encoded=malloc(size)
   assert(bool(encoded),"WebP output copy allocation")
   memcpy(encoded,data,size)
   webp_free(data)
   free(output)
   def payload=init_str(encoded,size)
   assert(to_str(slice(payload,0,4,1))=="RIFF" && to_str(slice(payload,8,12,1))=="WEBP","invalid WebP RIFF header")
   assert(find(payload,"VP8 ")>=0 && find(payload,"VP8L")<0,"expected lossy VP8 payload")
   if rgba { assert(find(payload,"ALPH")>=0,"RGBA source did not preserve WebP alpha chunk") }
   def dimensions=malloc(8)
   assert(bool(dimensions),"WebP dimension result allocation")
   store32(dimensions,0,0)
   store32(dimensions,0,4)
   assert(webp_get_info(encoded,size,dimensions,ptr_add(dimensions,4))!=0,"independent WebP header parse")
   assert(load32(dimensions,0)==width && load32(dimensions,4)==height,"WebP dimensions changed")
   free(dimensions)
   def path="etc/assets/images/tests/"+stem+".webp"
   assert(file_write(path,payload),"write "+path)
   def decoded=malloc(width*height*4)
   assert(bool(decoded),"WebP decode buffer allocation")
   assert(bool(webp_decode_rgba(encoded,size,decoded,width*height*4,width*4)),"independent libwebp decode")
   def golden=init_str(decoded,width*height*4)
   assert(file_write("etc/assets/images/tests/"+stem+".rgba",golden),"write decoded RGBA oracle")
   free(decoded)
   free(encoded)
}

#main {
   def dims=[[3,2],[15,17],[17,31],[31,16],[65,49]]
   def qualities=[25,60,90]
   mut total=0
   mut di=0
   while di<dims.len {
      def width=int(dims[di][0])
      def height=int(dims[di][1])
      def count=width*height
      def rgb=malloc(count*3)
      def rgba=malloc(count*4)
      def mt=malloc(624*4)
      def idx=malloc(4)
      assert(bool(rgb)&&bool(rgba)&&bool(mt)&&bool(idx),"fixture buffer allocation")
      mt_seed(mt,0x575038+di)
      store32(idx,624,0)
      mut pixel=0
      while pixel<count {
         mut c=0
         while c<3 {
            def value=mt_byte(mt,idx)
            store8(rgb,value,pixel*3+c)
            store8(rgba,value,pixel*4+c)
            c+=1
         }
         def x=pixel%width
         def y=pixel/width
         store8(rgba,(x*17+y*31+di*23)&255,pixel*4+3)
         pixel+=1
      }
      if di==0 {
         def expected=[91,44,104,24,192,194,147,68,214,188,172,62,14,222,148,64,57,68]
         mut check=0
         while check<expected.len {
            assert(load8(rgb,check)==int(expected[check]),"Python-compatible MT19937 byte stream")
            check+=1
         }
      }
      mut mode=0
      while mode<2 {
         def is_rgba=mode==1
         mut qi=0
         while qi<qualities.len {
            def quality=int(qualities[qi])
            def label=is_rgba?"rgba":"rgb"
            def stem="ui-vp8-pillow-"+label+"-"+to_str(width)+"x"+to_str(height)+"-q"+to_str(quality)
            encode(stem,width,height,is_rgba?rgba:rgb,is_rgba,quality)
            qi+=1 total+=1
         }
         mode+=1
      }
      free(rgb) free(rgba) free(mt) free(idx)
      di+=1
   }
   assert(total==30,"expected 30 VP8 RGB/RGBA fixtures")
   print("Generated ",total," independent libwebp VP8 fixtures")
}
