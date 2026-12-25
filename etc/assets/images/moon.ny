#!/bin/ny
;; moon.png is a compact, stylized near-side material map derived from the
;; 2025 color map in NASA's CGI Moon Kit:
;; https://science.nasa.gov/svs/cgi-moon-kit/
;; NASA Scientific Visualization Studio, visualizer Ernie Wright; source data
;; from the NASA/GSFC/Arizona State University LROC Hapke-normalized WAC mosaic.
;; Polar regions in the source use LRO laser-altimeter albedo data.
;;
;; Pinned source URL (2048 x 1024 JPEG):
;; https://assets.science.nasa.gov/content/dam/science/cds/svs/a000000/a004700/a004720/lroc_color_2k.jpg
;; Source SHA-256:
;; f7130a1822681fa7512d7dcfd40db8c10b9ba4f06777910348698260ed7a2170
;; Decoded output RGBA SHA-256 (256 x 256, row-major):
;; 2abb15cee8aa4b12b4e1a1796a68eea2bedc926ddc759678613822af6a7a4b00
;;
;; Orientation: crop the central half, source columns 512 through 1535.
;; This covers longitude -90..+90 degrees and latitude +90..-90 degrees;
;; north is up, lunar east is right. The shader lookup is
;; u = 0.5 + longitude/pi, v = 0.5 - latitude/pi.
;;
;; Processing: decode the pinned JPEG with Nytrix's native image library,
;; convert sRGB channels to linear Rec.709 luminance, area-filter each 4 x 4
;; source block to one output texel, then encode
;; clamp((luminance - 0.18) / 0.60, 0, 1) as grayscale RGB with opaque alpha.
;; The explicit float32 stages and ties-to-even quantization preserve the
;; existing checked-in RGBA bytes. No invented basins, noise or crater marks
;; are added. The source and output hashes reject silent source/codec drift.
;;
;; Rendering contract: load as linear RGBA8, with linear filtering, mipmaps
;; and clamp addressing. These bytes are scalar material values, not sRGB
;; colors: do not use an sRGB GPU texture format. The sky shader remaps them
;; to reflectance 0.42..0.72 for the restrained grayscale scene palette;
;; spherical phase lighting and atmospheric transmission remain separate.
;; This reduced, contrast-adjusted asset retains recognizable geography;
;; it is not scientific albedo or a topographic model.
;;
;; Regenerate from the repository root with the pinned local JPEG:
;;   ny --run=aot -O2 etc/assets/images/moon.ny /path/to/lroc_color_2k.jpg
;; Optional destination:
;;   ny --run=aot -O2 etc/assets/images/moon.ny /path/to/lroc_color_2k.jpg --output /tmp/moon.png
;; The session's already-downloaded source is .awareness/lroc-color-2k-nasa.jpg.
;; No network or external generator is used; only core image/math/hash APIs.
;; Leave NYTRIX_C_LIB unset to use the native image codecs. The renderer loads
;; the checked-in PNG and does not run this generator. If NASA revises its
;; source, review and update this provenance and both hashes explicitly.
use core
use core.math (pow,floor)
use core.math.hash (sha256_hex)
use core.math.parse.img as img
use core.os (file_read)
use core.os.args (argc,argv)

fn as_f32(ptr scratch,f64 value) f64 {
   store32_f32(scratch,value)
   float(load32_f32(scratch))
}

fn quantize_even(f64 value) int {
   if value<=0.0 { return 0 }
   if value>=255.0 { return 255 }
   def int lower=floor(value)
   def f64 fraction=value-float(lower)
   lower+((fraction>0.5 || (fraction==0.5 && (lower&1)!=0)) ? 1 : 0)
}

fn generate(str source,str destination) {
   def input=file_read(source)
   assert(is_ok(input),"Cannot read lunar source: "+source)
   def str raw=unwrap(input)
   assert(sha256_hex(raw)=="f7130a1822681fa7512d7dcfd40db8c10b9ba4f06777910348698260ed7a2170",
      "Source differs from the documented NASA 2025 map; review provenance before regenerating")
   def image=img.decode(raw,".jpg")
   assert(is_dict(image) && int(image["width"])==2048 && int(image["height"])==1024,"Expected the 2048x1024 NASA map")
   def int channels=int(image["channels"])
   assert(channels>=3,"Expected RGB source channels")
   def str pixels=image["data"]
   def ptr linear=malloc(256*8),scratch=malloc(4)
   assert(linear && scratch,"Lunar conversion allocation")
   for channel in range(256) {
      def f64 v=float(channel)/255.0
      store64_f64(linear,v<=0.04045 ? v/12.92 : float(pow((v+0.055)/1.055,2.4)),channel*8)
   }
   def str output=init_str(malloc(256*256*4+32),256*256*4)
   def f64 offset=as_f32(scratch,0.18),span=as_f32(scratch,0.60)
   for y in range(256) { for x in range(256) {
      mut f64 vertical=0.0
      for row in range(4) {
         mut f64 horizontal=0.0
         for column in range(4) {
            def int at=((y*4+row)*2048+512+x*4+column)*channels
            def f64 r=float(load64_f64(linear,load8(pixels,at)*8))
            def f64 g=float(load64_f64(linear,load8(pixels,at+1)*8))
            def f64 b=float(load64_f64(linear,load8(pixels,at+2)*8))
            horizontal+=as_f32(scratch,r*0.2126+g*0.7152+b*0.0722)
         }
         vertical+=as_f32(scratch,horizontal*0.25)
      }
      def f64 luminance=as_f32(scratch,vertical*0.25)
      def f64 scaled=as_f32(scratch,as_f32(scratch,luminance-offset)/span)
      def int value=quantize_even(as_f32(scratch,scaled*255.0)),at=(y*256+x)*4
      store8(output,value,at) store8(output,value,at+1)
      store8(output,value,at+2) store8(output,255,at+3)
   } }
   free(linear) free(scratch)
   assert(sha256_hex(output)=="2abb15cee8aa4b12b4e1a1796a68eea2bedc926ddc759678613822af6a7a4b00",
      "Lunar conversion differs from the pinned RGBA output")
   def saved=img.save({"width":256,"height":256,"channels":4,"data":output},destination,"png")
   assert(is_ok(saved),"Cannot write lunar material: "+destination)
   print(destination+": 256x256 RGBA; pinned source and decoded-pixel hashes match")
}

fn regenerate() {
   assert(argc()==2 || (argc()==4 && argv(2)=="--output"),
      "Usage: moon.ny /path/to/lroc_color_2k.jpg [--output /path/to/moon.png]")
   generate(argv(1),argc()==4 ? argv(3) : "etc/assets/images/moon.png")
}
regenerate()
