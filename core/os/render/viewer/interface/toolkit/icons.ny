;; Keywords: viewer icons ui glyph toolbar os render
;; Icon glyph names and compact drawing helpers for viewer and editor controls.
;; References:
;; - core.os.render.viewer.interface.toolkit.gui
module core.os.render.viewer.interface.toolkit.icons(tone_mask, icon_tex, icon_sprite, file_sprite, sprite_pixels, set_scale, warm_sprites, stable_texture_id, clear_cache)
use core
use core.str as str
use core.os.fs as osfs
use core.os.render.viewer.base.diagnostics.dump as ui_profile
use core.os.render as render
use core.os.render.viewer.graphics.texture.atlas as atlas
use core.os.render.viewer.graphics.assets.viewer as assets
use core.os.render.viewer.interface.toolkit.desktopicons as desktop_icons
use core.math.parse.img.svg as svg

mut dict _cache = dict(32)
mut dict _sprite_cache = dict(64)
mut list _pages = []
mut int _default_pixels = 18

fn _ensure_caches() int {
   if !is_dict(_cache) { _cache = dict(32) }
   if !is_dict(_sprite_cache) { _sprite_cache = dict(64) }
   0
}

fn clear_cache() int {
   "Clears cached icon texture ids."
   _cache = dict(32)
   _sprite_cache = dict(64)
   for page in _pages { atlas.atlas_destroy(page) }
   _pages = []
   desktop_icons.clear_cache()
   0
}

fn stable_texture_id(candidate) int {
   "Normalizes a newly-uploaded texture id for renderer backends."
   ;; The upload may be a cache hit. The newest texture can belong to
   ;; another icon, and a failed upload must never select it.
   def id = int(candidate)
   id > 0 ? id : -1
}

fn icon_tex(name, int raster_size=48) int {
   "Loads or returns the cached texture id for a named SVG icon."
   _ensure_caches()
   def trace = ui_profile.env_truthy_cached("NY_GUI_ICON_TRACE")
   def key = str.lower(str.strip(to_str(name)))
   if key.len == 0 { return -1 }
   raster_size = int(max(16, min(1024, raster_size)))
   def cache_key = key + "@" + to_str(raster_size)
   if _cache.contains(cache_key) {
      def cached = int(_cache.get(cache_key, -1))
      if cached >= 0 { return cached }
      if cached == -2 { return -1 }
   }
   def path = assets.icon_path(key)
   if !osfs.is_file(path) {
      if trace { ui_profile.print_text("[gui:icon] missing key=" + key + " path=" + path) }
      _cache[cache_key] = -2
      return -1
   }
   mut tex = -1
   def im = svg.load_path(path, raster_size)
   if im && is_dict(im) {
      ;; Standalone immutable sprites are suitable for BC7; the mutable
      ;; sprite pages and glyph atlases keep their existing raw upload API.
      tex = render.texture_upload_image_ex(im, path, 37, false, false, 1, 33071, 33071, "gui_icon:" + cache_key, true, "ui")
      tex = stable_texture_id(tex)
   } elif trace {
      ui_profile.print_text("[gui:icon] svg-decode-failed key=" + key + " path=" + path + " err=" + svg.last_error())
   }
   if tex > 0 {
      _cache[cache_key] = tex
      if trace { ui_profile.print_text("[gui:icon] loaded key=" + key + " tex=" + to_str(tex) + " path=" + path) }
   } else {
      ;; Retry transient GPU failures after the context becomes available.
      if !is_dict(im) { _cache[cache_key] = -2 }
      if trace { ui_profile.print_text("[gui:icon] load-failed key=" + key + " path=" + path) }
   }
   tex
}

fn sprite_pixels(f64 dp, f64 scale=1.0) int {
   "Round the requested edge once in framebuffer pixels, including compact icons below 16px."
   int(max(1, min(1024, int(dp * scale + 0.5))))
}

fn set_scale(f64 scale) {
   _default_pixels = sprite_pixels(18.0, scale)
}

fn _page(int pixels, bool fresh=false) any {
   if !fresh && _pages.len > 0 { return _pages[_pages.len - 1] }
   atlas.atlas_set_backend(render.get_active_backend_name())
   def edge = pixels > 1020 ? 2048 : 1024
   def page = atlas.atlas_create(edge, edge, render.FONT_FILTER_LINEAR, true)
   if is_dict(page) { _pages = _pages.append(page) }
   page
}

fn _ink(str name) str {
   match name {
      "check", "add", "play", "asset_loaded", "proof", "test", "checklist" -> "ok"
      "pause", "asset_unload", "timer", "file_3d", "folder" -> "warn"
      "trash", "error", "debug" -> "danger"
      "save", "info", "history", "home", "terminal", "term", "sim_step", "asset_camera", "asset_light", "asset_material", "asset_texture", "asset_animation", "nyc", "file_code" -> "accent"
      "alert", "axis_x", "kernel", "lock" -> "danger"
      "alloc", "atom", "axis_z", "book", "cache", "callable", "cloud", "code" -> "accent"
      "collections", "compiler", "cps", "database", "dependent", "dice", "dict", "functional" -> "accent"
      "gauge", "globe", "hash", "io", "iter", "library", "math", "mem" -> "accent"
      "mod", "moon", "network", "nytrix", "os", "parser", "progress", "range" -> "accent"
      "reflect", "regex", "repl", "report", "route", "runtime", "server", "set" -> "accent"
      "sound", "str", "tbuf", "tree", "tuple", "unicode", "workflow" -> "accent"
      "axis_y", "effect", "glob", "image", "prover", "refresh", "shield", "tactic" -> "ok"
      "box", "comptime", "counter", "cpu", "git_branch", "key", "package", "primitives" -> "warn"
      "rss", "script", "sun", "tag", "zap" -> "warn"
      _ -> "text_dim"
   }
}

fn tone_mask(str rgba) str {
   "Map a two-tone icon to a neutral value ramp once at atlas insertion. Preserve edge coverage."
   def n=rgba.len
   if n<4 || n%4!=0 { return "" }
   def ptr src=__ffi_untag_ptr(rgba)
   mut lo,hi,i=1020,0,0
   while i<n {
      if load8(src,i+3)==255 {
         def l=load8(src,i)+2*load8(src,i+1)+load8(src,i+2)
         if l<lo { lo=l }
         if l>hi { hi=l }
      }
      i+=4
   }
   if hi<=lo { return "" }
   def ptr dst=malloc(n+1)
   if !dst { return "" }
   i=0
   while i<n {
      def l=load8(src,i)+2*load8(src,i+1)+load8(src,i+2)
      def shade=l>=hi ? 255 : l<=lo ? 184 : 184+int((l-lo)*71/(hi-lo))
      store8(dst,shade,i)
      store8(dst,shade,i+1)
      store8(dst,shade,i+2)
      store8(dst,load8(src,i+3),i+3)
      i+=4
   }
   store8(dst,0,n)
   init_str(dst,n)
}

fn _pack(str name, int pixels, dict bucket) any {
   mut fallback=name
   mut path=""
   mut any im=nil
   mut bool themed=false
   if str.startswith(name,"desktop:") {
      def parts=str.split(name,":")
      if parts.len!=3 { return -1 }
      fallback=parts[2]
      im=desktop_icons.artwork(parts[1],pixels)
      themed=is_dict(im)
      if themed { path=im.get("path","") }
      else {
         ;; A missing desktop icon shares the bundled atlas allocation.
         ;; Keep its normal glyph identity so resized draws use the same art.
         return _lookup(bucket,fallback,pixels)
      }
   } else {
      path=assets.icon_path(fallback)
      if !osfs.is_file(path) { return -1 }
      im=svg.load_path(path,pixels,true)
   }
   if !is_dict(im) {
      if ui_profile.env_truthy_cached("NY_GUI_ICON_TRACE") { ui_profile.print_text("[gui:icon] " + path + " " + svg.last_error()) }
      return -1
   }
   def w, h = int(im.get("width", 0)), int(im.get("height", 0))
   mut data = im.get("data", 0)
   if w <= 0 || h <= 0 || !data { return -1 }
   mut shaded=false
   if !themed && !im.get("tintable",false) && (name=="file" || name=="file_code" || name=="folder" || name=="nyc" || name=="text_file") {
      def mask=tone_mask(data)
      if mask.len>0 { data=mask shaded=true }
   }
   ;; The same glyph can appear at several sizes in one frame. Only allocate
   ;; the packed atlas key on a cache miss, never on a hot draw.
   def id = name + "@" + to_str(pixels)
   mut a = _page(pixels)
   if !is_dict(a) { return -1 }
   mut uv = atlas.atlas_add(a, id, w, h, data)
   if !is_list(uv) {
      ;; Keep the old page alive for previously issued UVs and cached draws.
      a = _page(pixels, true)
      if !is_dict(a) { return -1 }
      uv = atlas.atlas_add(a, id, w, h, data)
   }
   if !is_list(uv) || uv.len != 4 { return -1 }
   def spr = {"name": name, "ink": _ink(fallback), "desktop":themed, "shaded": shaded, "tintable": im.get("tintable", false), "px": pixels, "width":w, "height":h, "tex": -1, "uv": uv, "page": _pages.len - 1}
   bucket[name] = spr
   spr
}

fn _bucket(int pixels) dict {
   _ensure_caches()
   mut sizes = _sprite_cache.get(pixels, nil)
   if !is_dict(sizes) {
      sizes = dict(32)
      _sprite_cache[pixels] = sizes
   }
   sizes
}

fn _lookup(dict sizes, str key, int pixels) any {
   if key.len == 0 { return -1 }
   if sizes.contains(key) { return sizes[key] }
   def spr = _pack(key, pixels, sizes)
   sizes[key] = is_dict(spr) ? spr : -1
   spr
}

fn _publish(any spr) any {
   if !is_dict(spr) { return -1 }
   if int(spr.get("tex", -1)) >= 0 { return spr }
   def page = _pages[int(spr["page"])]
   if atlas.atlas_flush(page) == 0 { spr["tex"] = atlas.atlas_texture_id(page) }
   spr
}

fn icon_sprite(name, int raster_size=0) any {
   "Return a cached atlas sprite at the requested physical edge."
   def pixels = raster_size > 0 ? sprite_pixels(float(raster_size)) : _default_pixels
   def sizes = _bucket(pixels)
   if is_str(name) && sizes.contains(name) { return _publish(sizes[name]) }
   _publish(_lookup(sizes, str.lower(str.strip(to_str(name))), pixels))
}

fn file_sprite(str file,bool directory,str fallback="",int raster_size=0) any {
   "Use desktop file artwork when available; retain the caller's bundled glyph."
   def glyph=fallback=="" ? (directory ? "folder" : "file") : str.lower(str.strip(fallback))
   def mime=desktop_icons.mime_type(file,directory)
   if mime=="" { return icon_sprite(glyph,raster_size) }
   icon_sprite("desktop:"+mime+":"+glyph,raster_size)
}

fn warm_sprites(any names, int raster_size=0) int {
   "Pack a group before uploading. Each dirty page is flushed once."
   if !is_list(names) { return 0 }
   def pixels = raster_size > 0 ? sprite_pixels(float(raster_size)) : _default_pixels
   def sizes = _bucket(pixels)
   mut pending = []
   mut count = 0
   for name in names {
      def key = str.lower(str.strip(to_str(name)))
      def known = sizes.contains(key)
      def spr = _lookup(sizes, key, pixels)
      if !known && is_dict(spr) { count += 1 }
      if is_dict(spr) && int(spr["tex"]) < 0 { pending = pending.append(spr) }
   }
   if pending.len > 0 {
      mut textures = []
      for page in _pages {
         def tex = atlas.atlas_flush(page) == 0 ? atlas.atlas_texture_id(page) : -1
         textures = textures.append(tex)
      }
      for spr in pending { spr["tex"] = textures[int(spr["page"])] }
   }
   count
}

#main {
   assert(clear_cache() == 0 && icon_tex("") == -1, "viewer icons basics")
   print("✓ core.os.render.viewer.interface.toolkit.icons self-test passed")
}
