#!/bin/ny
;; Regenerate logo.png from the adjacent, editable logo.svg using Nytrix's
;; native SVG rasterizer and PNG encoder. The SVG is the source of truth for
;; geometry, gradients, clipping and soft shadows; no traced coordinates,
;; pre-rendered pixels, Python, browser or external converter are used here.
;;
;; From the repository root:
;;   ny --run=aot -O2 etc/assets/images/logo.ny
;;   ny --run=aot -O2 etc/assets/images/logo.ny --size 256 --output /tmp/logo.png
;; Optional --source /path/to/logo.svg selects another SVG. The default output
;; is a 512 x 512 RGBA PNG with transparent margins and the SVG's full viewBox.
;; Leave NYTRIX_C_LIB unset to use the native image codecs.
use core
use core.str (atoi)
use core.os.args (argc,argv)
use core.math.parse.img as img
use core.math.parse.img.svg as svg

fn regenerate() {
   mut str source="etc/assets/images/logo.svg",destination="etc/assets/images/logo.png"
   mut int size=512,index=1
   while index<argc() {
      def str option=argv(index)
      assert(index+1<argc(),"Expected a value after "+option)
      def str value=argv(index+1)
      if option=="--source" { source=value }
      elif option=="--output" { destination=value }
      elif option=="--size" { size=atoi(value) }
      else { assert(false,"Usage: logo.ny [--source logo.svg] [--output logo.png] [--size 1..1024]") }
      index+=2
   }
   assert(size>=1 && size<=1024,"Logo size must be between 1 and 1024 pixels")
   def image=svg.load_path(source,size,true)
   assert(is_dict(image),"Cannot render "+source+": "+svg.last_error())
   assert(int(image.get("channels",0))==4,"Expected transparent RGBA SVG output")
   assert(is_ok(img.save(image,destination,"png")),"Cannot write "+destination)
   def int width=int(image.get("width",0)),height=int(image.get("height",0))
   print(destination+": "+to_str(width)+"x"+to_str(height)+" RGBA from "+source)
}
regenerate()
