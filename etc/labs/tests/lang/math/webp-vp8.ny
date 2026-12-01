use core
use core.math.parse.data.vp8 as vp8

#main {
   def bytes="9002009d012a0300020000c01225a80274470064807e8002dd9f393a8000fefe2e7ff886fffed7ff8eb1ffbfce9f7fddfa2d32ffd6121fbc4a8898225deffeaf4ffc53cae91d3fffc80ffffabd3ff14f2ba474ffc5d1fe78e213bb507e78e21388c00000".unhex
   def p=malloc(bytes.len+32)
   mut i=0
   while i<bytes.len { store8(p,bytes[i],i) i+=1 }
   def data=init_str(p,bytes.len)
   def img=vp8.decode(data,0,data.len)
   assert(img, "native VP8 keyframe")
   assert(img["width"]==3 && img["height"]==2)
   assert(img["channels"]==4 && img["data"].len==24)
   def expected=[108,73,5,255,171,145,122,255,31,25,88,255,255,223,155,255,89,64,40,255,0,0,53,255]
   i=0
   while i<24 {
      assert(load8(img["data"],i)==int(expected[i]),"VP8 RGBA channel mismatch")
      i+=1
   }
   assert(vp8.decode(data,0,9)==0)
   print("VP8 native keyframe ok")
}
