use core
use core.os (file_write)
use core.math.parse.img as image
use core.math.parse.img.webp as webp

#main {
   def raw = malloc(4*6+32)
   def pixels = init_str(raw,24)
   mut i = 0
   while i < 6 {
      store8(pixels,23,i*4)
      store8(pixels,91,i*4+1)
      store8(pixels,177,i*4+2)
      store8(pixels,129,i*4+3)
      i += 1
   }
   def img = {"data":pixels,"width":3,"height":2,"channels":4}
   def encoded = webp.encode(img)
   assert(is_str(encoded) && encoded.len > 20,"WebP encoder emits bytes")
   assert(load8(encoded,0)==82 && load8(encoded,8)==87,"RIFF WebP signature")
   assert(file_write("/tmp/ny-webp-encode.webp",encoded),"write the fixture Pillow re-decodes")
   def decoded = webp.decode(encoded)
   assert(decoded && decoded["width"]==3 && decoded["height"]==2)
   assert(decoded["data"] == pixels,"native VP8L round trip")
   def saved = image.save(img,"/tmp/ny-webp-facade.webp")
   assert(saved,"image facade .webp save")
   assert(image.encode(img,"webp") == encoded,"image facade encode")
   def varied_raw = malloc(4*6+32)
   def varied_pixels = init_str(varied_raw,24)
   i = 0
   while i < 6 {
      def v = (i & 1) ? 24 : 23
      store8(varied_pixels,v,i*4)
      store8(varied_pixels,v+68,i*4+1)
      store8(varied_pixels,v+154,i*4+2)
      store8(varied_pixels,v+106,i*4+3)
      i += 1
   }
   def varying = {"data":varied_pixels,"width":3,"height":2,"channels":4}
   def varied_encoded = webp.encode(varying)
   assert(is_str(varied_encoded),"two-symbol component alphabets encode")
   assert(file_write("/tmp/ny-webp-varied.webp",varied_encoded))
   def varied_decoded = webp.decode(varied_encoded)
   assert(varied_decoded && varied_decoded["width"]==3 && varied_decoded["height"]==2)
   assert(varied_decoded["data"] == varied_pixels,"non-solid native VP8L round trip")
   store8(varied_pixels,25,8)
   def many_encoded = webp.encode(varying)
   assert(is_str(many_encoded),"three-symbol component alphabet encodes")
   assert(file_write("/tmp/ny-webp-many.webp",many_encoded))
   def many_decoded = webp.decode(many_encoded)
   assert(many_decoded && many_decoded["data"]==varied_pixels,"arbitrary alphabet native round trip")
   def complex_raw = malloc(4*64+32)
   def complex_pixels = init_str(complex_raw,256)
   i = 0
   while i < 64 {
      store8(complex_pixels,(i*37+11)&255,i*4)
      store8(complex_pixels,(i*73+19)&255,i*4+1)
      store8(complex_pixels,(i*109+29)&255,i*4+2)
      store8(complex_pixels,(i*151+47)&255,i*4+3)
      i += 1
   }
   def complex_img = {"data":complex_pixels,"width":8,"height":8,"channels":4}
   def complex_encoded = webp.encode(complex_img)
   assert(is_str(complex_encoded),"full-byte component alphabets encode")
   assert(file_write("/tmp/ny-webp-complex.webp",complex_encoded))
   def complex_decoded = webp.decode(complex_encoded)
   assert(complex_decoded && complex_decoded["width"]==8 && complex_decoded["height"]==8)
   assert(complex_decoded["data"]==complex_pixels,"complex native VP8L round trip")
   def alphabet_raw = malloc(4*256+32)
   def alphabet_pixels = init_str(alphabet_raw,1024)
   i = 0
   while i < 256 {
      store8(alphabet_pixels,i,i*4)
      store8(alphabet_pixels,(i*73+19)&255,i*4+1)
      store8(alphabet_pixels,(i*109+29)&255,i*4+2)
      store8(alphabet_pixels,(i*151+47)&255,i*4+3)
      i += 1
   }
   def alphabet_img = {"data":alphabet_pixels,"width":16,"height":16,"channels":4}
   def alphabet_encoded = webp.encode(alphabet_img)
   assert(is_str(alphabet_encoded),"all 256 component symbols encode")
   assert(file_write("/tmp/ny-webp-alphabet.webp",alphabet_encoded))
   def alphabet_decoded = webp.decode(alphabet_encoded)
   assert(alphabet_decoded && alphabet_decoded["data"]==alphabet_pixels,"full component alphabet native round trip")
   def repeat_raw = malloc(4*128+32)
   def repeat_pixels = init_str(repeat_raw,512)
   i = 0
   while i < 128 {
      def c = i & 3
      store8(repeat_pixels,c*31+7,i*4)
      store8(repeat_pixels,c*47+13,i*4+1)
      store8(repeat_pixels,c*59+17,i*4+2)
      store8(repeat_pixels,255-c*23,i*4+3)
      i += 1
   }
   def repeat_img = {"data":repeat_pixels,"width":16,"height":8,"channels":4}
   def repeat_encoded = webp.encode(repeat_img)
   assert(is_str(repeat_encoded) && repeat_encoded.len < 512,"repeated pixels use LZ77 matches")
   assert(file_write("/tmp/ny-webp-repeat.webp",repeat_encoded))
   def repeat_decoded = webp.decode(repeat_encoded)
   assert(repeat_decoded && repeat_decoded["data"]==repeat_pixels,"LZ77 native round trip")
   def cache_raw = malloc(4*128+32)
   def cache_pixels = init_str(cache_raw,512)
   mut seed = 1
   i = 0
   while i < 128 {
      seed = (seed*1664525+1013904223)&0xffffffff
      def c = seed >> 29
      store8(cache_pixels,c*23+3,i*4)
      store8(cache_pixels,c*37+7,i*4+1)
      store8(cache_pixels,c*51+11,i*4+2)
      store8(cache_pixels,255-c*17,i*4+3)
      i += 1
   }
   def cache_img = {"data":cache_pixels,"width":16,"height":8,"channels":4}
   def cache_encoded = webp.encode(cache_img)
   assert(is_str(cache_encoded) && cache_encoded.len < 512,"repeated non-adjacent pixels use color cache")
   assert(file_write("/tmp/ny-webp-cache.webp",cache_encoded))
   def cache_decoded = webp.decode(cache_encoded)
   assert(cache_decoded && cache_decoded["data"]==cache_pixels,"color-cache native round trip")
   def gray_raw = malloc(4+32)
   def gray_pixels = init_str(gray_raw,4)
   store8(gray_pixels,130,0)
   store8(gray_pixels,130,1)
   store8(gray_pixels,130,2)
   store8(gray_pixels,255,3)
   def gray_img = {"data":gray_pixels,"width":1,"height":1,"channels":4}
   def gray_lossy = webp.encode_lossy(gray_img)
   assert(is_str(gray_lossy),"baseline lossy VP8 keyframe emitted")
   assert(load8(gray_lossy,12)==86 && load8(gray_lossy,13)==80 && load8(gray_lossy,14)==56,"lossy output uses a VP8 chunk, not VP8L")
   assert(file_write("/tmp/ny-webp-vp8-lossy.webp",gray_lossy))
   def gray_decoded = webp.decode(gray_lossy)
   assert(gray_decoded && gray_decoded["width"]==1 && gray_decoded["height"]==1)
   assert(gray_decoded["data"]==gray_pixels,"native VP8 keyframe round trip")
   def gray_rgb_raw = malloc(3+32)
   def gray_rgb_pixels = init_str(gray_rgb_raw,3)
   store8(gray_rgb_pixels,130,0)
   store8(gray_rgb_pixels,130,1)
   store8(gray_rgb_pixels,130,2)
   def gray_rgb_img = {"data":gray_rgb_pixels,"width":1,"height":1,"channels":3}
   def gray_rgb_lossy = webp.encode_lossy(gray_rgb_img)
   assert(is_str(gray_rgb_lossy),"baseline lossy VP8 accepts RGB input")
   assert(file_write("/tmp/ny-webp-vp8-rgb.webp",gray_rgb_lossy))
   print("native WebP lossless encode ok")
}
