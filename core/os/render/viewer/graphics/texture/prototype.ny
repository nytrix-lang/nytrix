;; Native source for the twelve 512px Prototype Grid variants. The integer
;; layout, grayscale palette and block lettering preserve every decoded pixel
;; of the former Inkscape SVG exports, including their two-pixel tile borders.
module core.os.render.viewer.graphics.texture.prototype(variants,raster,encode)
use core
use core.math.parse.img.png as png

def variants=[
   "dark_large","dark_small","dark_dotted",
   "dark_large_text","dark_small_text","dark_dotted_text",
   "light_large","light_small","light_dotted",
   "light_large_text","light_small_text","light_dotted_text"
]

fn _glyph(int ch) list {
   ;; Width followed by top-to-bottom bit rows. These are the pixel outlines
   ;; of the SVG's PROTOTYPE / 512x512px labels, not a platform font lookup.
   if ch==80 { return [4,14,9,14,8,8] }
   if ch==82 { return [4,14,9,9,14,9] }
   if ch==79 { return [4,6,9,9,9,6] }
   if ch==84 { return [3,7,2,2,2,2] }
   if ch==89 { return [4,9,9,7,1,6] }
   if ch==69 { return [3,7,4,7,4,7] }
   if ch==53 { return [4,15,8,6,1,14] }
   if ch==49 { return [2,3,1,1,1,1] }
   if ch==50 { return [4,14,1,6,8,15] }
   if ch==120 { return [3,0,5,2,5,5] }
   if ch==112 { return [4,0,14,9,9,14,8,8] }
   [0]
}

fn _label(str data,str text,int top,int scale,int gap,int value,int channels) {
   def int rgba=value | (value<<8) | (value<<16) | (255<<24)
   mut int left=16
   for i in range(text.len) {
      def list glyph=_glyph(load8(text,i))
      def int width=int(glyph[0])
      for row in range(1,glyph.len) {
         def int bits=int(glyph[row])
         for col in range(width) {
            if (bits & (1<<(width-1-col)))==0 { continue }
            for y in range(scale) {
               def int offset=((top+(row-1)*scale+y)*512+left+col*scale)*channels
               for x in range(scale) {
                  if channels==4 { store32(data,rgba,offset+x*4) }
                  else { store8(data,value,offset+x) }
               }
            }
         }
      }
      left+=width*scale+gap
   }
}

fn _raster(str variant,int channels) any {
   mut int kind=-1
   for i in range(variants.len) {
      if variants[i]==variant { kind=i break }
   }
   if kind<0 { return 0 }
   def bool dark=kind<6
   def int pattern=kind%3
   def bool dotted=pattern==2
   def int shift=pattern==0 ? 8 : 6
   def bool labelled=(kind%6)>=3
   def raw=malloc(512*512*channels+32)
   if !raw { return 0 }
   def str data=init_str(raw,512*512*channels)
   mut int y=0
   while y<512 {
      def int y64=y&63,y128=y&127,y256=y&255
      mut int x=0
      while x<512 {
         def int x64=x&63,x128=x&127,x256=x&255
         def bool major=x256==0 || x256==255 || y256==0 || y256==255
         def bool minor=x64==0 || x64==63 || y64==0 || y64==63
         def bool even=!dotted && (((x>>shift)+(y>>shift))&1)==0
         mut int value=dark ? (even ? 89 : 77) : (even ? 217 : 255)
         if minor { value=dark ? (even ? 92 : 80) : (even ? 211 : 248) }
         if major { value=dark ? (even ? 116 : 106) : (even ? 169 : 198) }
         if dotted && (((x128==0 || x128==127) && (y128<8 || y128>=120)) ||
            ((y128==0 || y128==127) && (x128<8 || x128>=120))) {
            value=dark ? (major ? 241 : 239) : (major ? 19 : 23)
         }
         if channels==4 { store32(data,value | (value<<8) | (value<<16) | (255<<24),(y*512+x)*4) }
         else { store8(data,value,y*512+x) }
         x+=1
      }
      y+=1
   }
   if labelled {
      def int value=dark ? 229 : 51
      _label(data,"PROTOTYPE",16,4,3,value,channels)
      _label(data,"512x512px",43,2,2,value,channels)
   }
   {"width":512,"height":512,"channels":channels,"data":data}
}

fn raster(str variant) any {
   "Create the named grid as an independent packed RGBA8 image, or 0 for an unknown variant."
   _raster(variant,4)
}

fn encode(str variant) any {
   "Encode a grid with the native PNG writer; no external image, SVG or font is needed."
   ;; All pixels are opaque gray. One-channel PNG scans a quarter as many
   ;; bytes while decoding to exactly the same RGBA pixels in the renderer.
   def image=_raster(variant,1)
   if !image { return 0 }
   ;; The grid is periodic; a fixed Up filter is optimal enough and avoids
   ;; the adaptive filter scoring pass over all five filters per row.
   image["filter"]=2
   png.encode(image)
}
