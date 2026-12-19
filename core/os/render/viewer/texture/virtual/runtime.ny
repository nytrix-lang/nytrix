;; RVT1: compact procedural base-color layers, composited in linear light
;; into requested virtual texels. Power-of-two cell masks have an exact
;; analytic box integral at every mip, including the always-resident tail.
;; With NY_UI_VIRTUAL_TEXTURES=1, place <base-image>.rvt beside a static
;; glTF base-color image using a linear clamp-to-edge sampler. Example:
;; {"version":1,"size":2048,"base":[24,55,18,255],"layer":[235,175,70,255],
;;  "opacity":200,"cells":32,"pattern":"checker"}
;; size/cells are powers of two; cells are per axis, pattern is checker,
;; stripes_x or stripes_y. RGBA and opacity are bytes. Even cells receive
;; the overlay; odd cells retain the base. Recipes are immutable per load.
module core.os.render.viewer.texture.virtual.runtime(recipe, bake_region)
use core
use core.math
use core.os.render.viewer.texture as tex

fn _rgba(any value) bool {
   if !is_list(value) || value.len != 4 { return false }
   for c in value { if !is_int(c) || c < 0 || c > 255 { return false } }
   true
}

fn _blend(list a, list b, f64 weight) int {
   mut int packed = 0
   for c in range(4) {
      def f64 x = float(a[c])/255.0
      def f64 y = float(b[c])/255.0
      def v = c == 3 ? int((x+(y-x)*weight)*255.0+0.5) :
         tex.linear_to_srgb_u8(tex.srgb_to_linear_chan(x)*(1.0-weight)+tex.srgb_to_linear_chan(y)*weight)
      packed = packed | (v << (c*8))
   }
   packed
}

fn recipe(any raw) dict {
   "Validate a versioned procedural recipe; colors are sRGB bytes, opacity is a linear mask multiplier. No image-sized allocation."
   if !is_dict(raw) || raw.get("version",0) != 1 { return {} }
   def size = raw.get("size",0)
   def cells = raw.get("cells",0)
   def opacity = raw.get("opacity",-1)
   def pattern = raw.get("pattern","")
   def base = raw.get("base",0)
   def layer = raw.get("layer",0)
   if !is_int(size) || size < 2048 || size > 16384 || (size & (size-1)) != 0 ||
      !is_int(cells) || cells < 2 || cells > size || (cells & (cells-1)) != 0 ||
      !is_int(opacity) || opacity < 0 || opacity > 255 ||
      (pattern != "checker" && pattern != "stripes_x" && pattern != "stripes_y") ||
      !_rgba(base) || !_rgba(layer) { return {} }
   def f64 weight = float(opacity)/255.0
   {"size":size,"cells":cells,"pattern":pattern,
      "off":_blend(base,layer,0.0),"on":_blend(base,layer,weight),
      "average":_blend(base,layer,weight*0.5)}
}

fn bake_region(dict r, ptr dst, int dim, int x0, int y0, int width, int height) bool {
   "Generate one mip rectangle, including clamped one-texel gutters. Work is proportional to the requested rectangle, never logical resolution."
   if r.len == 0 || !dst || dim <= 0 || (dim & (dim-1)) != 0 || dim > int(r.get("size")) ||
      width <= 0 || height <= 0 || width > 130 || height > 130 { return false }
   def cells = int(r.get("cells"))
   def on = int(r.get("on"))
   def off = int(r.get("off"))
   def avg = int(r.get("average"))
   def pattern = r.get("pattern")
   if dim < cells {
      for i in range(width*height) { store32(dst,avg,i*4) }
      return true
   }
   def step = dim/cells
   for y in range(height) {
      def cy = int(clamp(y0+y,0,dim-1))/step
      for x in range(width) {
         def cx = int(clamp(x0+x,0,dim-1))/step
         def bit = pattern == "stripes_x" ? cx : (pattern == "stripes_y" ? cy : cx+cy)
         store32(dst,(bit & 1) == 0 ? on : off,(y*width+x)*4)
      }
   }
   true
}
