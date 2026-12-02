use core
use core.os (file_read)
use core.math.parse.img.jpeg as jpeg

#main {
   def cmyk=jpeg.decode(unwrap(file_read("etc/labs/tests/code/probes/ui/fixtures/ui-jpeg-cmyk.jpg")))
   assert(cmyk && cmyk["width"]==32 && cmyk["height"]==24)
   def ycck=jpeg.decode(unwrap(file_read("etc/labs/tests/code/probes/ui/fixtures/ui-jpeg-ycck.jpg")))
   assert(ycck && ycck["width"]==32 && ycck["height"]==24)
   def progressive=jpeg.decode(unwrap(file_read("etc/labs/tests/code/probes/ui/fixtures/ui-jpeg-cmyk-progressive.jpg")))
   def expected=unwrap(file_read("etc/labs/tests/code/probes/ui/fixtures/ui-jpeg-cmyk-progressive.rgba"))
   assert(progressive && progressive["width"]==32 && progressive["height"]==24)
   def actual=progressive["data"]
   assert(actual.len==expected.len)
   mut max_error=0
   mut i=0
   while i<expected.len {
      mut delta=load8(actual,i)-load8(expected,i)
      if delta<0 { delta=0-delta }
      if delta>max_error { max_error=delta }
      i+=1
   }
   assert(max_error<=3, "progressive CMYK maximum channel error")
   print("JPEG CMYK/YCCK tests ok")
}
