;; Keywords: image svg vector parse
;; Native SVG image loader for Nytrix with 4 x 4 sample coverage.
;; Linear gradient paints, clip paths and chained drop shadows retain the
;; source artwork's colors and transparent margins when rasterizing assets.
;; References:
;; - core.math.parse.img
;; - core.math.parse
module core.math.parse.img.svg(decode, load_path, available, last_error, backend_name)
use core
use core.dict as dict_api
use core.str as str
use core.math as math
use core.os as os
use core.os.atomic as atom
use core.str (ascii_is_digit, ascii_is_alpha)

mut _svg_last_error = ""

fn _svg_set_error(any msg) bool {
   _svg_last_error = to_str(msg)
   false
}

fn last_error() str {
   "Returns the last native SVG decoder error."
   _svg_last_error
}

fn backend_name() str {
   "Returns the active SVG backend."
   "native-ny-svg"
}

fn available() bool {
   "Returns whether the native Ny SVG backend is available."
   true
}

fn _looks_like_svg(any data) bool {
   if !is_str(data) || data.len < 4 { return false }
   mut i = 0
   def limit = min(data.len - 3, 768)
   while i < limit {
      if load8(data, i) == 60 {
         def c1 = load8(data, i + 1) | 32
         def c2 = load8(data, i + 2) | 32
         def c3 = load8(data, i + 3) | 32
         if c1 == 115 && c2 == 118 && c3 == 103 { return true }
      }
      i += 1
   }
   false
}

fn _svg_node(str name, any attrs=0) dict {
   mut n = dict(4)
   n["name"] = name
   n["attr"] = is_dict(attrs) ? attrs : dict()
   n["children"] = []
   n
}

fn _is_space(int c) bool { c <= 32 }

fn _is_path_cmd(int c) bool {
   c == 65 || c == 67 || c == 72 || c == 76 || c == 77 || c == 81 || c == 83 || c == 84 || c == 86 || c == 90 || c == 97 || c == 99 || c == 104 || c == 108 || c == 109 || c == 113 || c == 115 || c == 116 || c == 118 || c == 122
}

fn _skip_sep(str s, int p) int {
   while p < s.len {
      def c = load8(s, p)
      if c <= 32 || c == 44 { p += 1 }
      else { break }
   }
   p
}

fn _skip_ws(str s, int p) int {
   while p < s.len && _is_space(load8(s, p)) { p += 1 }
   p
}

fn _attr_key_stop(int c) bool {
   c <= 32 || c == 47 || c == 61 || c == 62
}

fn _parse_tag_attrs(str s, int p) list {
   mut attrs = dict(64)
   while p < s.len {
      p = _skip_ws(s, p)
      if p >= s.len || load8(s, p) == 47 || load8(s, p) == 62 { break }
      mut kb = Builder(32)
      while p < s.len {
         def c = load8(s, p)
         if _attr_key_stop(c) { break }
         kb = builder_append(kb, chr(c))
         p += 1
      }
      def key = builder_to_str(kb)
      builder_free(kb)
      p = _skip_ws(s, p)
      if p < s.len && load8(s, p) == 61 {
         p += 1
         p = _skip_ws(s, p)
         def int quote_byte = load8(s, p)
         mut val = ""
         if quote_byte == 34 || quote_byte == 39 {
            p += 1
            mut quoted_builder = Builder(64)
            while p < s.len && load8(s, p) != quote_byte {
               quoted_builder = builder_append(quoted_builder, chr(load8(s, p)))
               p += 1
            }
            val = builder_to_str(quoted_builder)
            builder_free(quoted_builder)
            if p < s.len { p += 1 }
         } else {
            mut bare_builder = Builder(64)
            while p < s.len {
               def c = load8(s, p)
               if c <= 32 || c == 47 || c == 62 { break }
               bare_builder = builder_append(bare_builder, chr(c))
               p += 1
            }
            val = builder_to_str(bare_builder)
            builder_free(bare_builder)
         }
         if key.len > 0 { attrs[key] = val }
      } else {
         if key.len > 0 { attrs[key] = true }
      }
   }
   [attrs, p]
}

fn _need_text(str name) bool { name == "style" || name == "title" || name == "desc" || name == "text" || name == "tspan" }

fn _parse_svg_tree(str data) dict {
   mut p = 0
   mut dict root = dict()
   mut stack = []
   mut need_text = false
   while p < data.len {
      if load8(data, p) != 60 {
         if need_text && stack.len > 0 {
            mut parent = stack[stack.len - 1]
            mut txt = to_str(parent.get("text", ""))
            txt += chr(load8(data, p))
            parent["text"] = txt
         }
         p += 1
         continue
      }
      p += 1
      if p >= data.len { break }
      def c0 = load8(data, p)
      if c0 == 33 || c0 == 63 {
         while p < data.len && load8(data, p) != 62 { p += 1 }
         if p < data.len { p += 1 }
         continue
      }
      if c0 == 47 {
         while p < data.len && load8(data, p) != 62 { p += 1 }
         if p < data.len { p += 1 }
         if stack.len > 0 { stack.pop() }
         need_text = stack.len > 0 && _need_text(str.lower(to_str(stack[stack.len - 1].get("name", ""))))
         continue
      }
      mut nb = Builder(24)
      while p < data.len {
         def c = load8(data, p)
         if c <= 32 || c == 47 || c == 62 { break }
         nb = builder_append(nb, chr(c))
         p += 1
      }
      def name = builder_to_str(nb)
      builder_free(nb)
      def ar = _parse_tag_attrs(data, p)
      def attrs = ar[0]
      p = int(ar[1])
      mut self_closing = false
      p = _skip_ws(data, p)
      if p < data.len && load8(data, p) == 47 {
         self_closing = true
         p += 1
      }
      if p < data.len && load8(data, p) == 62 { p += 1 }
      if name.len == 0 { continue }
      def node = _svg_node(name, attrs)
      if root.len == 0 { root = node }
      if stack.len > 0 {
         def parent = stack[stack.len - 1]
         mut children = parent.get("children", [])
         children = children.append(node)
         parent["children"] = children
      }
      if !self_closing { stack = stack.append(node) }
      need_text = _need_text(str.lower(name))
   }
   root
}

fn _read_num(str s, int p) list {
   while p < s.len && (load8(s, p) <= 32 || load8(s, p) == 44) { p += 1 }
   def token_start = p
   if p < s.len && (load8(s, p) == 45 || load8(s, p) == 43) { p += 1 }
   mut digit_count = 0
   while p < s.len && load8(s, p) >= 48 && load8(s, p) <= 57 { digit_count += 1 p += 1 }
   if p < s.len && load8(s, p) == 46 {
      p += 1
      while p < s.len && load8(s, p) >= 48 && load8(s, p) <= 57 { digit_count += 1 p += 1 }
   }
   if digit_count > 0 && p < s.len && ((load8(s, p) | 32) == 101) {
      def ep = p
      p += 1
      if p < s.len && (load8(s, p) == 45 || load8(s, p) == 43) { p += 1 }
      mut exponent_digits = 0
      while p < s.len && load8(s, p) >= 48 && load8(s, p) <= 57 { exponent_digits += 1 p += 1 }
      if exponent_digits == 0 { p = ep }
   }
   if digit_count == 0 { return [false, 0.0, token_start] }
   [true, str.atof(str.str_slice(s, token_start, s.len)), p]
}

fn _number_list(any raw) list {
   def s = to_str(raw)
   mut xs = []
   mut p = 0
   while p < s.len {
      def r = _read_num(s, p)
      if r.get(0, false) {
         xs = xs.append(float(r.get(1, 0.0)))
         p = int(r.get(2, p + 1))
      } else {
         p += 1
      }
   }
   xs
}

fn _num(any raw, f64 fallback=0.0) f64 {
   if is_int(raw) || is_float(raw) { return float(raw) }
   def s = str.strip(to_str(raw))
   if s.len == 0 { return fallback }
   def first = load8(s, 0)
   def numeric_start = ascii_is_digit(first) || first == 43 || first == 45 || first == 46
   if !numeric_start { return fallback }
   str.atof(s)
}

fn _clamp01(f64 v) f64 {
   if v < 0.0 { return 0.0 }
   if v > 1.0 { return 1.0 }
   v
}

fn _opacity(any raw, f64 fallback=1.0) f64 {
   if !raw { return fallback }
   if is_int(raw) || is_float(raw) { return _clamp01(float(raw)) }
   def s = str.strip(to_str(raw))
   if s.len == 0 { return fallback }
   def v = _num(s, fallback)
   _clamp01(str.endswith(s, "%") ? (v / 100.0) : v)
}

fn _rgba(int r, int g, int b, f64 a=1.0, any is_none=false) dict {
   mut d = dict(5)
   d["r"] = max(0, min(255, r))
   d["g"] = max(0, min(255, g))
   d["b"] = max(0, min(255, b))
   d["a"] = _clamp01(a)
   d["none"] = is_none
   d
}

fn _rgba_none() dict { _rgba(0, 0, 0, 0.0, true) }

fn _hex_byte(str s, int off) int {
   def hi = str.hex_val(load8(s, off))
   def lo = str.hex_val(load8(s, off + 1))
   if hi < 0 || lo < 0 { return 0 }
   (hi << 4) | lo
}

fn _parse_color(any raw, any inherited=0) dict {
   if !raw { return is_dict(inherited) ? inherited : _rgba(0, 0, 0, 1.0) }
   mut s = str.lower(str.strip(to_str(raw)))
   if s.len == 0 { return is_dict(inherited) ? inherited : _rgba(0, 0, 0, 1.0) }
   if s == "currentcolor" { return is_dict(inherited) ? inherited : _rgba(255, 255, 255, 1.0) }
   if s == "none" { return _rgba_none() }
   if s == "transparent" { return _rgba(0, 0, 0, 0.0) }
   if str.startswith(s, "url(") { return _rgba(242, 242, 242, 1.0) }
   if str.startswith(s, "#") {
      s = str.str_slice(s, 1, s.len)
      if s.len == 3 {
         def r = str.hex_val(load8(s, 0))
         def g = str.hex_val(load8(s, 1))
         def b = str.hex_val(load8(s, 2))
         return _rgba((r << 4) | r, (g << 4) | g, (b << 4) | b, 1.0)
      }
      if s.len >= 6 { return _rgba(_hex_byte(s, 0), _hex_byte(s, 2), _hex_byte(s, 4), 1.0) }
   }
   if str.startswith(s, "rgb") {
      def xs = _number_list(s)
      if xs.len >= 3 { return _rgba(int(xs[0]), int(xs[1]), int(xs[2]), 1.0) }
   }
   match s {
      "white" -> _rgba(255, 255, 255, 1.0)
      "black" -> _rgba(0, 0, 0, 1.0)
      "red" -> _rgba(255, 0, 0, 1.0)
      "green" -> _rgba(0, 128, 0, 1.0)
      "blue" -> _rgba(0, 0, 255, 1.0)
      _ -> is_dict(inherited) ? inherited : _rgba(0, 0, 0, 1.0)
   }
}

fn _paint_url_id(any raw) str {
   def s = str.strip(to_str(raw))
   if !str.startswith(str.lower(s), "url(") { return "" }
   def hash_pos = str.find(s, "#")
   if hash_pos < 0 { return "" }
   mut end = hash_pos + 1
   while end < s.len {
      def c = load8(s, end)
      if c == 41 || c <= 32 || c == 34 || c == 39 { break }
      end += 1
   }
   end > hash_pos + 1 ? str.str_slice(s, hash_pos + 1, end) : ""
}

fn _gradient_coord(any raw,f64 reference,f64 fallback) f64 {
   def s=str.strip(to_str(raw))
   if s.len==0 { return fallback }
   def v=_num(s,fallback)
   str.endswith(s,"%") ? v*reference*0.01 : v
}

fn _gradient_paint(dict defs, any raw, list matrix, list paths) any {
   def id = _paint_url_id(raw)
   if id.len <= 0 || !defs.contains(id) { return 0 }
   def node = defs[id]
   if !is_dict(node) { return 0 }
   def children = node.get("children", [])
   mut last = 0
   mut stops=[]
   mut f64 previous=0.0
   mut i = 0
   while i < children.len {
      def child = children.get(i)
      if is_dict(child) && str(str.lower(to_str(child.get("name", "")))) == "stop" {
         def attrs = child.get("attr", dict())
         def stop = _style_attr(attrs, "stop-color", 0)
         if stop {
            def c = _parse_color(stop, 0)
            def op = _style_attr(attrs, "stop-opacity", 0)
            if op && is_dict(c) {
               c["a"] = _clamp01(float(c.get("a", 1.0)) * _opacity(op, 1.0))
            }
            last = c
            previous=max(previous,_opacity(_style_attr(attrs,"offset","0"),0.0))
            stops=stops.append([previous,float(c["r"]),float(c["g"]),float(c["b"]),float(c["a"])])
         }
      }
      i += 1
   }
   if stops.len<2 || str.lower(to_str(node.get("name","")))!="lineargradient" { return last }
   def attrs=node.get("attr",dict())
   def local=str.lower(to_str(attrs.get("gradientUnits","objectBoundingBox")))!="userspaceonuse"
   mut transform=matrix
   mut f64 rw=float(defs.get("__viewport_w",1.0)),rh=float(defs.get("__viewport_h",1.0))
   if local {
      def bounds=_sub_path_bounds(paths)
      mut f64 x0=1e30,y0=1e30,x1= -1e30,y1= -1e30
      for b in bounds { x0=min(x0,float(b[0])) y0=min(y0,float(b[1])) x1=max(x1,float(b[2])) y1=max(y1,float(b[3])) }
      if x1<=x0 || y1<=y0 { return last }
      transform=_mat_mul(transform,[x1-x0,0.0,0.0,y1-y0,x0,y0])
      rw=1.0 rh=1.0
   }
   transform=_mat_mul(transform,_transform_matrix(attrs.get("gradientTransform","")))
   def f64 determinant=float(transform[0])*float(transform[3])-float(transform[1])*float(transform[2])
   if math.abs(determinant)<1e-12 { return last }
   def f64 x0=_gradient_coord(attrs.get("x1","0%"),rw,0.0),y0=_gradient_coord(attrs.get("y1","0%"),rh,0.0)
   def f64 dx=_gradient_coord(attrs.get("x2","100%"),rw,rw)-x0,dy=_gradient_coord(attrs.get("y2","0%"),rh,0.0)-y0
   def f64 length2=dx*dx+dy*dy
   if length2<1e-12 { return last }
   def f64 ax=(float(transform[3])*dx-float(transform[1])*dy)/(determinant*length2)
   def f64 ay=(float(transform[0])*dy-float(transform[2])*dx)/(determinant*length2)
   def f64 bias= -ax*float(transform[4])-ay*float(transform[5])-(x0*dx+y0*dy)/length2
   def paint=_rgba(0,0,0,1.0)
   paint["linear"]=[ax,ay,bias,stops,to_str(attrs.get("spreadMethod","pad"))]
   paint
}

fn _color_alpha(dict c, f64 opacity=1.0) f64 {
   if bool(c.get("none", false)) { return 0.0 }
   _clamp01(float(c.get("a", 1.0)) * opacity)
}

fn _style_lookup(str style, str key) any {
   if style.len == 0 { return 0 }
   def parts = str.split(style, ";")
   mut i = 0
   while i < parts.len {
      def part = to_str(parts[i])
      def colon = str.find(part, ":")
      if colon >= 0 {
         def k = str.lower(str.strip(str.str_slice(part, 0, colon)))
         if k == key { return str.strip(str.str_slice(part, colon + 1, part.len)) }
      }
      i += 1
   }
   0
}

fn _parse_css(str text) dict {
   mut rules = dict(64)
   mut p = 0
   while p < text.len {
      while p < text.len && load8(text, p) <= 32 { p += 1 }
      if p >= text.len { break }
      if load8(text, p) == 47 && p + 1 < text.len && load8(text, p + 1) == 42 {
         p += 2
         while p + 1 < text.len && !(load8(text, p) == 42 && load8(text, p + 1) == 47) { p += 1 }
         p += 2
         continue
      }
      if load8(text, p) == 47 && p + 1 < text.len && load8(text, p + 1) == 47 {
         while p < text.len && load8(text, p) != 10 { p += 1 }
         continue
      }
      def sel_start = p
      while p < text.len && load8(text, p) != 123 {
         if load8(text, p) == 125 { break }
         p += 1
      }
      def sel_raw = str.strip(str.str_slice(text, sel_start, p))
      if p < text.len && load8(text, p) == 123 { p += 1 }
      mut props = dict(16)
      while p < text.len && load8(text, p) != 125 {
         while p < text.len && load8(text, p) <= 32 { p += 1 }
         if p >= text.len || load8(text, p) == 125 { break }
         mut key_b = Builder(32)
         while p < text.len && load8(text, p) != 58 {
            key_b = builder_append(key_b, chr(load8(text, p)))
            p += 1
         }
         def key = str.strip(str.lower(builder_to_str(key_b)))
         builder_free(key_b)
         if p < text.len { p += 1 }
         while p < text.len && load8(text, p) <= 32 { p += 1 }
         mut val_b = Builder(64)
         while p < text.len && load8(text, p) != 59 && load8(text, p) != 125 {
            val_b = builder_append(val_b, chr(load8(text, p)))
            p += 1
         }
         def val = str.strip(builder_to_str(val_b))
         builder_free(val_b)
         if key.len > 0 && val.len > 0 { props[key] = val }
         if p < text.len && load8(text, p) == 59 { p += 1 }
      }
      if p < text.len { p += 1 }
      if sel_raw.len > 0 && props.len > 0 {
         def sels = str.split(sel_raw, ",")
         mut si = 0
         while si < sels.len {
            def s = str.strip(to_str(sels[si]))
            if s.len > 0 {
               if rules.contains(s) {
                  mut existing = rules[s]
                  def pkeys = dict_keys(props)
                  mut pi = 0
                  while pi < pkeys.len {
                     existing[pkeys[pi]] = props[pkeys[pi]]
                     pi += 1
                  }
               } else {
                  rules[s] = props
               }
            }
            si += 1
         }
      }
   }
   rules
}

fn _css_class_props(dict rules, str class_name) dict {
   if class_name.len == 0 { return dict() }
   def dot_sel = "." + class_name
   def val = rules.get(dot_sel, 0)
   is_dict(val) ? val : dict()
}

fn _attr(any attrs, str key, any fallback=0) any {
   if !is_dict(attrs) { return fallback }
   attrs.get(key, fallback)
}

fn _style_attr(any attrs, str key, any fallback=0) any {
   if !is_dict(attrs) { return fallback }
   def style_val = _style_lookup(to_str(attrs.get("style", "")), key)
   if style_val { return style_val }
   attrs.get(key, fallback)
}

fn _mat_identity() list { [1.0, 0.0, 0.0, 1.0, 0.0, 0.0] }

fn _mat_mul(list a, list b) list {
   [
      float(a[0]) * float(b[0]) + float(a[2]) * float(b[1]),
      float(a[1]) * float(b[0]) + float(a[3]) * float(b[1]),
      float(a[0]) * float(b[2]) + float(a[2]) * float(b[3]),
      float(a[1]) * float(b[2]) + float(a[3]) * float(b[3]),
      float(a[0]) * float(b[4]) + float(a[2]) * float(b[5]) + float(a[4]),
      float(a[1]) * float(b[4]) + float(a[3]) * float(b[5]) + float(a[5])
   ]
}

fn _mat_apply(list m, f64 x, f64 y) list {
   [float(m[0]) * x + float(m[2]) * y + float(m[4]), float(m[1]) * x + float(m[3]) * y + float(m[5])]
}

fn _mat_translate(f64 x, f64 y) list { [1.0, 0.0, 0.0, 1.0, x, y] }

fn _mat_scale(f64 x, f64 y) list { [x, 0.0, 0.0, y, 0.0, 0.0] }

fn _mat_rotate(f64 deg) list {
   def r = deg * math.PI / 180.0
   def c = math.cos(r)
   def s = math.sin(r)
   [c, s, -s, c, 0.0, 0.0]
}

fn _transform_matrix(any raw) list {
   def s = to_str(raw)
   mut p = 0
   mut out = _mat_identity()
   while p < s.len {
      while p < s.len && !ascii_is_alpha(load8(s, p)) { p += 1 }
      def start = p
      while p < s.len && (ascii_is_alpha(load8(s, p)) || load8(s, p) == 45) { p += 1 }
      if start >= p { break }
      def name = str.lower(str.str_slice(s, start, p))
      while p < s.len && load8(s, p) != 40 { p += 1 }
      if p >= s.len { break }
      p += 1
      def arg_start = p
      mut depth = 1
      while p < s.len && depth > 0 {
         def c = load8(s, p)
         if c == 40 { depth += 1 }
         elif c == 41 { depth -= 1 }
         if depth > 0 { p += 1 }
      }
      def args = _number_list(str.str_slice(s, arg_start, p))
      if p < s.len && load8(s, p) == 41 { p += 1 }
      mut local = _mat_identity()
      if name == "translate" && args.len >= 1 {
         local = _mat_translate(float(args[0]), args.len > 1 ? float(args[1]) : 0.0)
      } elif name == "scale" && args.len >= 1 {
         local = _mat_scale(float(args[0]), args.len > 1 ? float(args[1]) : float(args[0]))
      } elif name == "matrix" && args.len >= 6 {
         local = [float(args[0]), float(args[1]), float(args[2]), float(args[3]), float(args[4]), float(args[5])]
      } elif name == "rotate" && args.len >= 1 {
         local = _mat_rotate(float(args[0]))
         if args.len >= 3 {
            local = _mat_mul(_mat_translate(float(args[1]), float(args[2])), _mat_mul(local, _mat_translate(0.0 - float(args[1]), 0.0 - float(args[2]))))
         }
      }
      out = _mat_mul(out, local)
   }
   out
}

fn _state_root(list transform) dict {
   mut s = dict(10)
   s["fill"] = _rgba(0, 0, 0, 1.0)
   s["stroke"] = _rgba_none()
   s["stroke_width"] = 1.0
   s["stroke_linecap"] = "butt"
   s["stroke_linejoin"] = "miter"
   s["opacity"] = 1.0
   s["fill_rule"] = "nonzero"
   def ink = _rgba(255, 255, 255, 1.0)
   ink["contextual"] = true
   s["color"] = ink
   s["visibility"] = "visible"
   s["transform"] = transform
   s
}

fn _state_child(dict parent, any attrs) dict {
   mut s = dict_api.dict_clone(parent)
   def op = _opacity(_style_attr(attrs, "opacity", 1.0), 1.0)
   s["opacity"] = float(parent.get("opacity", 1.0)) * op
   def color_raw = _style_attr(attrs, "color", 0)
   if color_raw { s["color"] = _parse_color(color_raw, parent.get("color", _rgba(255, 255, 255, 1.0))) }
   def fill_raw = _style_attr(attrs, "fill", 0)
   if fill_raw {
      def fill_str = str.strip(to_str(fill_raw))
      s["_fill_url"] = 0
      if str.startswith(str.lower(fill_str), "url(") { s["_fill_url"] = fill_str }
      s["fill"] = _parse_color(fill_raw, s.get("color", _rgba(255, 255, 255, 1.0)))
   }
   def stroke_raw = _style_attr(attrs, "stroke", 0)
   if stroke_raw {
      def stroke_str = str.strip(to_str(stroke_raw))
      s["_stroke_url"] = 0
      if str.startswith(str.lower(stroke_str), "url(") { s["_stroke_url"] = stroke_str }
      s["stroke"] = _parse_color(stroke_raw, s.get("color", _rgba(255, 255, 255, 1.0)))
   }
   def fill_op = _style_attr(attrs, "fill-opacity", 0)
   if fill_op && is_dict(s["fill"]) {
      def fc = dict_api.dict_clone(s["fill"])
      fc["a"] = _clamp01(float(fc.get("a", 1.0)) * _opacity(fill_op, 1.0))
      s["fill"] = fc
   }
   def stroke_op = _style_attr(attrs, "stroke-opacity", 0)
   if stroke_op && is_dict(s["stroke"]) {
      def sc = dict_api.dict_clone(s["stroke"])
      sc["a"] = _clamp01(float(sc.get("a", 1.0)) * _opacity(stroke_op, 1.0))
      s["stroke"] = sc
   }
   def sw = _style_attr(attrs, "stroke-width", 0)
   if sw { s["stroke_width"] = max(0.0, _num(sw, float(s.get("stroke_width", 1.0)))) }
   def fr = _style_attr(attrs, "fill-rule", 0)
   if fr { s["fill_rule"] = str.lower(str.strip(to_str(fr))) }
   def tf = _style_attr(attrs, "transform", 0)
   if tf { s["transform"] = _mat_mul(s.get("transform", _mat_identity()), _transform_matrix(tf)) }
   def lc = _style_attr(attrs, "stroke-linecap", 0)
   if lc { s["stroke_linecap"] = str.lower(str.strip(to_str(lc))) }
   def lj = _style_attr(attrs, "stroke-linejoin", 0)
   if lj { s["stroke_linejoin"] = str.lower(str.strip(to_str(lj))) }
   def vis = _style_attr(attrs, "visibility", 0)
   if vis { s["visibility"] = str.lower(str.strip(to_str(vis))) }
   s
}

fn _pt(f64 x, f64 y) list { [x, y] }

fn _apply_path(list paths, list m) list {
   mut out = []
   mut i = 0
   while i < paths.len {
      def path = paths[i]
      mut p2 = []
      mut j = 0
      while j < path.len {
         def p = path[j]
         p2 = p2.append(_mat_apply(m, float(p[0]), float(p[1])))
         j += 1
      }
      if p2.len > 0 { out = out.append(p2) }
      i += 1
   }
   out
}

fn _arc_steps(f64 sweep, f64 radius, f64 scale, int minimum) int {
   ;; For a circular arc, sagitta <= r * angle² / 8. Keep chord error
   ;; under a quarter pixel for large previews, with a bounded path budget.
   if scale <= 0.0 { return minimum }
   int(max(float(minimum), min(256.0, math.ceil(math.abs(sweep) * math.sqrt(radius * scale * 0.5)))))
}

fn _append_cubic(list cur, f64 x0, f64 y0, f64 x1, f64 y1, f64 x2, f64 y2, f64 x3, f64 y3, f64 scale) list {
   def rough = max(max(math.abs(x1 - x0) + math.abs(y1 - y0), math.abs(x2 - x1) + math.abs(y2 - y1)), math.abs(x3 - x2) + math.abs(y3 - y2))
   def int base_steps = int(max(8.0, min(32.0, rough * 2.0)))
   def int seg = max(base_steps, int(min(192.0, math.ceil(math.sqrt(rough * scale * 6.0)))))
   mut i = 1
   while i <= seg {
      def t = float(i) / float(seg)
      def mt = 1.0 - t
      def x = mt * mt * mt * x0 + 3.0 * mt * mt * t * x1 + 3.0 * mt * t * t * x2 + t * t * t * x3
      def y = mt * mt * mt * y0 + 3.0 * mt * mt * t * y1 + 3.0 * mt * t * t * y2 + t * t * t * y3
      cur = cur.append(_pt(x, y))
      i += 1
   }
   cur
}

fn _append_quad(list cur, f64 x0, f64 y0, f64 x1, f64 y1, f64 x2, f64 y2, f64 scale) list {
   _append_cubic(cur, x0, y0, x0 + (2.0 / 3.0) * (x1 - x0), y0 + (2.0 / 3.0) * (y1 - y0), x2 + (2.0 / 3.0) * (x1 - x2), y2 + (2.0 / 3.0) * (y1 - y2), x2, y2, scale)
}

fn _angle_between(f64 ux, f64 uy, f64 vx, f64 vy) f64 {
   def dot = ux * vx + uy * vy
   def det = ux * vy - uy * vx
   math.atan2(det, dot)
}

fn _append_arc(list cur, f64 x0, f64 y0, f64 rx0, f64 ry0, f64 rot_deg, int large_arc, int sweep, f64 x, f64 y, f64 scale) list {
   mut f64 rx = math.abs(rx0)
   mut f64 ry = math.abs(ry0)
   if rx <= 0.000001 || ry <= 0.000001 || (math.abs(x - x0) < 0.000001 && math.abs(y - y0) < 0.000001) {
      return cur.append(_pt(x, y))
   }
   def f64 phi = rot_deg * math.PI / 180.0
   def f64 cos_phi = math.cos(phi)
   def f64 sin_phi = math.sin(phi)
   def f64 dx = (x0 - x) * 0.5
   def f64 dy = (y0 - y) * 0.5
   def f64 x1p = cos_phi * dx + sin_phi * dy
   def f64 y1p = 0.0 - sin_phi * dx + cos_phi * dy
   def f64 lam = (x1p * x1p) / (rx * rx) + (y1p * y1p) / (ry * ry)
   if lam > 1.0 {
      def f64 s = math.sqrt(lam)
      rx *= s
      ry *= s
   }
   def f64 rx2 = rx * rx
   def f64 ry2 = ry * ry
   def f64 x1p2 = x1p * x1p
   def f64 y1p2 = y1p * y1p
   mut f64 rad = (rx2 * ry2 - rx2 * y1p2 - ry2 * x1p2) / max(0.000001, rx2 * y1p2 + ry2 * x1p2)
   if rad < 0.0 { rad = 0.0 }
   def f64 sign = (large_arc == sweep) ? -1.0 : 1.0
   def f64 coef = sign * math.sqrt(rad)
   def f64 cxp = coef * (rx * y1p / ry)
   def f64 cyp = coef * (0.0 - ry * x1p / rx)
   def f64 cx = cos_phi * cxp - sin_phi * cyp + (x0 + x) * 0.5
   def f64 cy = sin_phi * cxp + cos_phi * cyp + (y0 + y) * 0.5
   def f64 ux = (x1p - cxp) / rx
   def f64 uy = (y1p - cyp) / ry
   def f64 vx = (0.0 - x1p - cxp) / rx
   def f64 vy = (0.0 - y1p - cyp) / ry
   mut f64 theta = _angle_between(1.0, 0.0, ux, uy)
   mut f64 delta = _angle_between(ux, uy, vx, vy)
   if sweep == 0 && delta > 0.0 { delta -= 2.0 * math.PI }
   if sweep != 0 && delta < 0.0 { delta += 2.0 * math.PI }
   def minimum = int(max(4.0, min(48.0, math.ceil(math.abs(delta) / (math.PI / 8.0)))))
   def int seg = _arc_steps(delta, max(rx, ry), scale, minimum)
   mut int i = 1
   while i <= seg {
      def f64 a = theta + delta * float(i) / float(seg)
      def f64 ca = math.cos(a)
      def f64 sa = math.sin(a)
      cur = cur.append(_pt(cx + cos_phi * rx * ca - sin_phi * ry * sa, cy + sin_phi * rx * ca + cos_phi * ry * sa))
      i += 1
   }
   cur
}

fn _path_finish(list paths, list cur) list {
   cur.len > 0 ? paths.append(cur) : paths
}

fn _path_flatten(any raw, f64 scale) list {
   def d = to_str(raw)
   mut paths = []
   mut cur = []
   mut p = 0
   mut cmd = 0
   mut x = 0.0
   mut y = 0.0
   mut sx = 0.0
   mut sy = 0.0
   mut last_cx = 0.0
   mut last_cy = 0.0
   mut last_qx = 0.0
   mut last_qy = 0.0
   mut last_cmd = 0
   while p < d.len {
      def iter_start = p
      p = _skip_sep(d, p)
      if p >= d.len { break
      }
      if bool(_is_path_cmd(load8(d, p))) {
         cmd = load8(d, p)
         p += 1
      } elif cmd == 0 {
         p += 1
         continue
      }
      def rel = cmd >= 97 && cmd <= 122
      def uc = rel ? (cmd - 32) : cmd
      if uc == 90 {
         if cur.len > 0 { cur = cur.append(_pt(sx, sy)) paths = paths.append(cur) cur = [] x = sx y = sy }
         last_cmd = uc
         continue
      }
      if uc == 77 {
         mut first = true
         while p < d.len {
            def group_start = p
            def r1 = _read_num(d, p)
            if r1.get(0, false) == false { break }
            def r2 = _read_num(d, int(r1.get(2, p + 1)))
            if r2.get(0, false) == false { break }
            p = int(r2.get(2, p + 1))
            if p <= group_start { break }
            mut nx = float(r1.get(1, 0.0))
            mut ny = float(r2.get(1, 0.0))
            if rel { nx += x ny += y }
            if first {
               paths = _path_finish(paths, cur)
               cur = [_pt(nx, ny)]
               sx = nx
               sy = ny
               first = false
            } else {
               cur = cur.append(_pt(nx, ny))
            }
            x = nx
            y = ny
         }
         last_cmd = 77
      } elif uc == 76 {
         while p < d.len {
            def group_start = p
            def r1 = _read_num(d, p)
            if r1.get(0, false) == false { break }
            def r2 = _read_num(d, int(r1.get(2, p + 1)))
            if r2.get(0, false) == false { break }
            p = int(r2.get(2, p + 1))
            if p <= group_start { break }
            x = (rel ? x : 0.0) + float(r1.get(1, 0.0))
            y = (rel ? y : 0.0) + float(r2.get(1, 0.0))
            cur = cur.append(_pt(x, y))
         }
         last_cmd = 76
      } elif uc == 72 {
         while p < d.len {
            def group_start = p
            def r = _read_num(d, p)
            if r.get(0, false) == false { break }
            p = int(r.get(2, p + 1))
            if p <= group_start { break }
            x = rel ? x + float(r.get(1, 0.0)) : float(r.get(1, 0.0))
            cur = cur.append(_pt(x, y))
         }
         last_cmd = 72
      } elif uc == 86 {
         while p < d.len {
            def group_start = p
            def r = _read_num(d, p)
            if r.get(0, false) == false { break }
            p = int(r.get(2, p + 1))
            if p <= group_start { break }
            y = rel ? y + float(r.get(1, 0.0)) : float(r.get(1, 0.0))
            cur = cur.append(_pt(x, y))
         }
         last_cmd = 86
      } elif uc == 67 {
         while p < d.len {
            def group_start = p
            def r1 = _read_num(d, p) if r1.get(0, false) == false { break }
            def r2 = _read_num(d, int(r1.get(2, p + 1))) if r2.get(0, false) == false { break }
            def r3 = _read_num(d, int(r2.get(2, p + 1))) if r3.get(0, false) == false { break }
            def r4 = _read_num(d, int(r3.get(2, p + 1))) if r4.get(0, false) == false { break }
            def r5 = _read_num(d, int(r4.get(2, p + 1))) if r5.get(0, false) == false { break }
            def r6 = _read_num(d, int(r5.get(2, p + 1))) if r6.get(0, false) == false { break }
            p = int(r6.get(2, p + 1))
            if p <= group_start { break }
            def x1 = (rel ? x : 0.0) + float(r1.get(1, 0.0))
            def y1 = (rel ? y : 0.0) + float(r2.get(1, 0.0))
            def x2 = (rel ? x : 0.0) + float(r3.get(1, 0.0))
            def y2 = (rel ? y : 0.0) + float(r4.get(1, 0.0))
            def x3 = (rel ? x : 0.0) + float(r5.get(1, 0.0))
            def y3 = (rel ? y : 0.0) + float(r6.get(1, 0.0))
            cur = _append_cubic(cur, x, y, x1, y1, x2, y2, x3, y3, scale)
            x = x3
            y = y3
            last_cx = x2
            last_cy = y2
         }
         last_cmd = 67
      } elif uc == 83 {
         while p < d.len {
            def group_start = p
            def r1 = _read_num(d, p) if r1.get(0, false) == false { break }
            def r2 = _read_num(d, int(r1.get(2, p + 1))) if r2.get(0, false) == false { break }
            def r3 = _read_num(d, int(r2.get(2, p + 1))) if r3.get(0, false) == false { break }
            def r4 = _read_num(d, int(r3.get(2, p + 1))) if r4.get(0, false) == false { break }
            p = int(r4.get(2, p + 1))
            if p <= group_start { break }
            def x1 = (last_cmd == 67 || last_cmd == 83) ? (2.0 * x - last_cx) : x
            def y1 = (last_cmd == 67 || last_cmd == 83) ? (2.0 * y - last_cy) : y
            def x2 = (rel ? x : 0.0) + float(r1.get(1, 0.0))
            def y2 = (rel ? y : 0.0) + float(r2.get(1, 0.0))
            def x3 = (rel ? x : 0.0) + float(r3.get(1, 0.0))
            def y3 = (rel ? y : 0.0) + float(r4.get(1, 0.0))
            cur = _append_cubic(cur, x, y, x1, y1, x2, y2, x3, y3, scale)
            x = x3
            y = y3
            last_cx = x2
            last_cy = y2
         }
         last_cmd = 83
      } elif uc == 81 {
         while p < d.len {
            def group_start = p
            def r1 = _read_num(d, p) if r1.get(0, false) == false { break }
            def r2 = _read_num(d, int(r1.get(2, p + 1))) if r2.get(0, false) == false { break }
            def r3 = _read_num(d, int(r2.get(2, p + 1))) if r3.get(0, false) == false { break }
            def r4 = _read_num(d, int(r3.get(2, p + 1))) if r4.get(0, false) == false { break }
            p = int(r4.get(2, p + 1))
            if p <= group_start { break }
            def x1 = (rel ? x : 0.0) + float(r1.get(1, 0.0))
            def y1 = (rel ? y : 0.0) + float(r2.get(1, 0.0))
            def x2 = (rel ? x : 0.0) + float(r3.get(1, 0.0))
            def y2 = (rel ? y : 0.0) + float(r4.get(1, 0.0))
            cur = _append_quad(cur, x, y, x1, y1, x2, y2, scale)
            x = x2
            y = y2
            last_qx = x1
            last_qy = y1
         }
         last_cmd = 81
      } elif uc == 84 {
         while p < d.len {
            def group_start = p
            def r1 = _read_num(d, p) if r1.get(0, false) == false { break }
            def r2 = _read_num(d, int(r1.get(2, p + 1))) if r2.get(0, false) == false { break }
            p = int(r2.get(2, p + 1))
            if p <= group_start { break }
            def x1 = (last_cmd == 81 || last_cmd == 84) ? (2.0 * x - last_qx) : x
            def y1 = (last_cmd == 81 || last_cmd == 84) ? (2.0 * y - last_qy) : y
            def x2 = (rel ? x : 0.0) + float(r1.get(1, 0.0))
            def y2 = (rel ? y : 0.0) + float(r2.get(1, 0.0))
            cur = _append_quad(cur, x, y, x1, y1, x2, y2, scale)
            x = x2
            y = y2
            last_qx = x1
            last_qy = y1
         }
         last_cmd = 84
      } elif uc == 65 {
         while p < d.len {
            def group_start = p
            def r1 = _read_num(d, p) if r1.get(0, false) == false { break }
            def r2 = _read_num(d, int(r1.get(2, p + 1))) if r2.get(0, false) == false { break }
            def r3 = _read_num(d, int(r2.get(2, p + 1))) if r3.get(0, false) == false { break }
            def r4 = _read_num(d, int(r3.get(2, p + 1))) if r4.get(0, false) == false { break }
            def r5 = _read_num(d, int(r4.get(2, p + 1))) if r5.get(0, false) == false { break }
            def r6 = _read_num(d, int(r5.get(2, p + 1))) if r6.get(0, false) == false { break }
            def r7 = _read_num(d, int(r6.get(2, p + 1))) if r7.get(0, false) == false { break }
            p = int(r7.get(2, p + 1))
            if p <= group_start { break }
            def nx = (rel ? x : 0.0) + float(r6.get(1, 0.0))
            def ny = (rel ? y : 0.0) + float(r7.get(1, 0.0))
            cur = _append_arc(cur, x, y, float(r1.get(1, 0.0)), float(r2.get(1, 0.0)), float(r3.get(1, 0.0)), int(r4.get(1, 0.0)) != 0 ? 1 : 0, int(r5.get(1, 0.0)) != 0 ? 1 : 0, nx, ny, scale)
            x = nx
            y = ny
         }
         last_cmd = 65
      } else {
         p += 1
      }
      if p <= iter_start {
         p = iter_start + 1
         cmd = 0
      }
   }
   _path_finish(paths, cur)
}

fn _rect_path(f64 x, f64 y, f64 w, f64 h, f64 rx, f64 ry, f64 scale) list {
   if w <= 0.0 || h <= 0.0 { return [] }
   rx = min(math.abs(rx), w * 0.5)
   ry = min(math.abs(ry), h * 0.5)
   if rx <= 0.0 || ry <= 0.0 { return [[_pt(x, y), _pt(x + w, y), _pt(x + w, y + h), _pt(x, y + h), _pt(x, y)]] }
   def n = _arc_steps(math.PI * 0.5, max(rx, ry), scale, 6)
   mut p = []
   mut i = 0
   while i <= n {
      def a = -math.PI * 0.5 + float(i) * (math.PI * 0.5 / float(n))
      p = p.append(_pt(x + w - rx + math.cos(a) * rx, y + ry + math.sin(a) * ry))
      i += 1
   }
   i = 0
   while i <= n {
      def a = float(i) * (math.PI * 0.5 / float(n))
      p = p.append(_pt(x + w - rx + math.cos(a) * rx, y + h - ry + math.sin(a) * ry))
      i += 1
   }
   i = 0
   while i <= n {
      def a = math.PI * 0.5 + float(i) * (math.PI * 0.5 / float(n))
      p = p.append(_pt(x + rx + math.cos(a) * rx, y + h - ry + math.sin(a) * ry))
      i += 1
   }
   i = 0
   while i <= n {
      def a = math.PI + float(i) * (math.PI * 0.5 / float(n))
      p = p.append(_pt(x + rx + math.cos(a) * rx, y + ry + math.sin(a) * ry))
      i += 1
   }
   [p.append(p[0])]
}

fn _ellipse_path(f64 cx, f64 cy, f64 rx, f64 ry, f64 scale) list {
   if rx <= 0.0 || ry <= 0.0 { return [] }
   mut p = []
   mut i = 0
   def n = _arc_steps(2.0 * math.PI, max(rx, ry), scale, 40)
   while i <= n {
      def a = float(i) * (2.0 * math.PI / float(n))
      p = p.append(_pt(cx + math.cos(a) * rx, cy + math.sin(a) * ry))
      i += 1
   }
   [p]
}

fn _points_path(any raw, bool close=false) list {
   def xs = _number_list(raw)
   mut p = []
   mut i = 0
   while i + 1 < xs.len {
      p = p.append(_pt(float(xs[i]), float(xs[i + 1])))
      i += 2
   }
   if close && p.len > 0 { p = p.append(p[0]) }
   p.len > 0 ? [p] : []
}

fn _line_path(f64 x1, f64 y1, f64 x2, f64 y2) list { [[_pt(x1, y1), _pt(x2, y2)]] }

fn _sub_path_bounds(list paths) list {
   mut result = []
   mut i = 0
   while i < paths.len {
      def path = paths[i]
      mut minx = 1000000000.0
      mut miny = 1000000000.0
      mut maxx = -1000000000.0
      mut maxy = -1000000000.0
      mut j = 0
      while j < path.len {
         def p = path[j]
         def x = float(p[0])
         def y = float(p[1])
         if x < minx { minx = x }
         if y < miny { miny = y }
         if x > maxx { maxx = x }
         if y > maxy { maxy = y }
         j += 1
      }
      result = result.append([minx, miny, maxx, maxy])
      i += 1
   }
   result
}

fn _winding_at(list paths, list bounds, f64 x, f64 y, bool evenodd=false) int {
   mut int winding = 0
   mut int i = 0
   while i < paths.len {
      def list b = bounds[i]
      if x >= float(b[0]) && x <= float(b[2]) && y >= float(b[1]) && y <= float(b[3]) {
         def list path = paths[i]
         mut int j = 0
         while j + 1 < path.len {
            def list p0 = path[j]
            def list p1 = path[j + 1]
            def f64 x0 = float(p0[0])
            def f64 y0 = float(p0[1])
            def f64 x1 = float(p1[0])
            def f64 y1 = float(p1[1])
            if y0 <= y {
               if y1 > y && ((x1 - x0) * (y - y0) - (x - x0) * (y1 - y0)) > 0.0 { winding += 1 }
            } elif y1 <= y && ((x1 - x0) * (y - y0) - (x - x0) * (y1 - y0)) < 0.0 {
               winding -= 1
            }
            j += 1
         }
      }
      i += 1
   }
   evenodd ? (math.abs(winding) % 2) : winding
}

fn _seg_dist2(f64 px, f64 py, f64 x0, f64 y0, f64 x1, f64 y1) f64 {
   def dx = x1 - x0
   def dy = y1 - y0
   def len2 = dx * dx + dy * dy
   mut t = len2 > 0.000001 ? ((px - x0) * dx + (py - y0) * dy) / len2 : 0.0
   t = _clamp01(t)
   def qx = x0 + dx * t
   def qy = y0 + dy * t
   def ex = px - qx
   def ey = py - qy
   ex * ex + ey * ey
}

fn _stroke_hit(list paths, list bounds, f64 x, f64 y, f64 width, str linecap="butt", str linejoin="miter") bool {
   def r = width * 0.5
   def r2 = r * r
   mut i = 0
   while i < paths.len {
      def b = bounds[i]
      if x >= float(b[0]) - r && x <= float(b[2]) + r && y >= float(b[1]) - r && y <= float(b[3]) + r {
         def path = paths[i]
         mut j = 0
         while j + 1 < path.len {
            def p0 = path[j]
            def p1 = path[j + 1]
            if _seg_dist2(x, y, float(p0[0]), float(p0[1]), float(p1[0]), float(p1[1])) <= r2 { return true }
            j += 1
         }
         if path.len > 0 {
            if linecap == "round" {
               def first = path[0]
               def last = path[path.len - 1]
               def dx1 = x - float(first[0])
               def dy1 = y - float(first[1])
               if dx1 * dx1 + dy1 * dy1 <= r2 { return true }
               if path.len > 1 {
                  def dx2 = x - float(last[0])
                  def dy2 = y - float(last[1])
                  if dx2 * dx2 + dy2 * dy2 <= r2 { return true }
               }
            }
            if linejoin == "round" && path.len > 2 {
               mut k = 1
               while k < path.len - 1 {
                  def pt = path[k]
                  def dx = x - float(pt[0])
                  def dy = y - float(pt[1])
                  if dx * dx + dy * dy <= r2 { return true }
                  k += 1
               }
            }
         }
      }
      i += 1
   }
   false
}

fn _path_bounds(list paths, f64 pad, int w, int h) list {
   mut minx = 1000000000.0
   mut miny = 1000000000.0
   mut maxx = -1000000000.0
   mut maxy = -1000000000.0
   mut int point_count = 0
   mut i = 0
   while i < paths.len {
      def path = paths[i]
      mut j = 0
      while j < path.len {
         def p = path[j]
         def x = float(p[0])
         def y = float(p[1])
         if x < minx { minx = x }
         if y < miny { miny = y }
         if x > maxx { maxx = x }
         if y > maxy { maxy = y }
         point_count += 1
         j += 1
      }
      i += 1
   }
   if point_count == 0 { return [0, 0, -1, -1] }
   def x0 = max(0, int(math.floor(minx - pad)))
   def y0 = max(0, int(math.floor(miny - pad)))
   def x1 = min(w - 1, int(math.ceil(maxx + pad)))
   def y1 = min(h - 1, int(math.ceil(maxy + pad)))
   [x0, y0, x1, y1]
}

fn _blend(any out, int off, dict color, f64 alpha) any {
   _blend_channels(out,off,float(color.get("r",0)),float(color.get("g",0)),float(color.get("b",0)),alpha)
}

fn _blend_channels(any out,int off,f64 sr,f64 sg,f64 sb,f64 alpha) any {
   alpha = _clamp01(alpha)
   if alpha <= 0.0 { return 0 }
   def dr = float(load8(out, off) & 255)
   def dg = float(load8(out, off + 1) & 255)
   def db = float(load8(out, off + 2) & 255)
   def da = float(load8(out, off + 3) & 255) / 255.0
   def oa = alpha + da * (1.0 - alpha)
   if oa <= 0.0 { return 0 }
   def r = (sr * alpha + dr * da * (1.0 - alpha)) / oa
   def g = (sg * alpha + dg * da * (1.0 - alpha)) / oa
   def b = (sb * alpha + db * da * (1.0 - alpha)) / oa
   store8(out, max(0, min(255, int(r + 0.5))), off)
   store8(out, max(0, min(255, int(g + 0.5))), off + 1)
   store8(out, max(0, min(255, int(b + 0.5))), off + 2)
   store8(out, max(0, min(255, int(oa * 255.0 + 0.5))), off + 3)
   0
}

fn _paint_blend(any out,int off,dict color,f64 alpha,f64 x,f64 y) {
   def gradient=color.get("linear",0)
   if !is_list(gradient) { _blend(out,off,color,alpha) return }
   mut f64 t=float(gradient[0])*x+float(gradient[1])*y+float(gradient[2])
   def spread=gradient[4]
   if spread=="repeat" { t-=math.floor(t) }
   elif spread=="reflect" { t-=2.0*math.floor(t*0.5) if t>1.0 { t=2.0-t } }
   def list stops=gradient[3]
   mut list lo=stops[0],hi=lo
   for stop in stops {
      hi=stop
      if t<float(stop[0]) { break }
      lo=stop
   }
   def f64 span=float(hi[0])-float(lo[0])
   def f64 mix=span>0.0 ? _clamp01((t-float(lo[0]))/span) : 0.0
   _blend_channels(out,off,
      float(lo[1])+(float(hi[1])-float(lo[1]))*mix,
      float(lo[2])+(float(hi[2])-float(lo[2]))*mix,
      float(lo[3])+(float(hi[3])-float(lo[3]))*mix,
      alpha*(float(lo[4])+(float(hi[4])-float(lo[4]))*mix))
}

fn _fill_events(list paths, list bounds, f64 y, int width) list {
   ;; A crossing contributes +/-1 from the left bound of its path up to
   ;; the crossing. Locate the first excluded 1/4-pixel sample by the same
   ;; strict cross-product test used for winding. No division at vertices.
   mut events = []
   mut int i = 0
   while i < paths.len {
      def list b = bounds[i]
      if y >= float(b[1]) && y <= float(b[3]) {
         def list path = paths[i]
         def first = int(max(0.0, min(float(width * 4), math.ceil(float(b[0]) * 4.0 - 0.5))))
         mut int j = 0
         while j + 1 < path.len {
            def list a = path[j]
            def list z = path[j + 1]
            j += 1
            def f64 y0 = float(a[1])
            def f64 y1 = float(z[1])
            if (y0 <= y) == (y1 <= y) { continue }
            def f64 x0 = float(a[0])
            def f64 lhs = (float(z[0]) - x0) * (y - y0)
            def f64 dy = y1 - y0
            mut int lo = first
            mut int hi = width * 4
            while lo < hi {
               def int mid = (lo + hi) / 2
               def f64 side = lhs - ((float(mid) + 0.5) * 0.25 - x0) * dy
               if dy > 0.0 ? side > 0.0 : side < 0.0 { lo = mid + 1 }
               else { hi = mid }
            }
            if lo > first {
               def positive = dy > 0.0 ? 1 : 0
               events = events.append(first * 2 + positive)
               events = events.append(lo * 2 + 1 - positive)
            }
         }
      }
      i += 1
   }
   sort(events)
}

fn _stroke_events(list paths, list bounds, f64 y, int width, f64 r, bool round_cap) list {
   ;; The points within a radius of one segment form a convex capsule.
   ;; At fixed y its hit samples occupy one interval. Find a hit near the
   ;; closest point, then bisect both boundaries using the distance test.
   mut events = []
   def f64 r2 = r * r
   mut int i = 0
   while i < paths.len {
      def list path = paths[i]
      def list b = bounds[i]
      i += 1
      if y < float(b[1]) - r || y > float(b[3]) + r { continue }
      mut int j = 0
      def count = path.len == 1 && round_cap ? 1 : path.len - 1
      while j < count {
         def list a = path[j]
         def list z = path[min(j + 1, path.len - 1)]
         j += 1
         def f64 y0 = float(a[1])
         def f64 y1 = float(z[1])
         if y < min(y0, y1) - r || y > max(y0, y1) + r { continue }
         def f64 x0 = float(a[0])
         def f64 x1 = float(z[0])
         def f64 t = y1 == y0 ? 0.5 : _clamp01((y - y0) / (y1 - y0))
         def f64 center = x0 + t * (x1 - x0)
         def int last = width * 4 - 1
         mut int hit = int(max(0.0, min(float(last), math.floor(center * 4.0 - 0.5))))
         if _seg_dist2((float(hit) + 0.5) * 0.25, y, x0, y0, x1, y1) > r2 {
            hit += 1
            if hit > last || _seg_dist2((float(hit) + 0.5) * 0.25, y, x0, y0, x1, y1) > r2 { continue }
         }
         mut int lo = 0
         mut int hi = hit
         while lo < hi {
            def int mid = (lo + hi) / 2
            if _seg_dist2((float(mid) + 0.5) * 0.25, y, x0, y0, x1, y1) <= r2 { hi = mid }
            else { lo = mid + 1 }
         }
         events = events.append(lo * 2 + 1)
         lo = hit + 1
         hi = last + 1
         while lo < hi {
            def int mid = (lo + hi) / 2
            if _seg_dist2((float(mid) + 0.5) * 0.25, y, x0, y0, x1, y1) <= r2 { lo = mid + 1 }
            else { hi = mid }
         }
         events = events.append(lo * 2)
      }
   }
   sort(events)
}

fn _fill_samples(ptr delta, list events, bool evenodd) {
   ;; Two adjacent changes encode a step between samples. A single prefix
   ;; sum then gives the exact 4 x 4 coverage for every pixel of this row.
   mut int winding = 0
   mut inside = false
   for event in events {
      def int sample = int(event) / 2
      winding += (int(event) & 1) == 1 ? 1 : -1
      def on = evenodd ? (winding & 1) != 0 : winding != 0
      if on == inside { continue }
      inside = on
      def int sign = on ? 1 : -1
      def int off = (sample / 4) * 8
      def int part = sample & 3
      store64(delta, load64_i(delta, off) + sign * (4 - part), off)
      if part != 0 { store64(delta, load64_i(delta, off + 8) + sign * part, off + 8) }
   }
}

fn _raster_rows(any out, int w, list paths, list bounds, list box, dict color, f64 alpha, bool evenodd, f64 radius, bool round_cap, ptr stop) bool {
   def bytes = (w + 1) * 8
   def ptr delta = malloc(bytes)
   if !delta { return false }
   defer { free(delta) }
   def int r = int(color.get("r"))
   def int g = int(color.get("g"))
   def int b = int(color.get("b"))
   def bool gradient=is_list(color.get("linear",0))
   mut int y = int(box[1])
   while y <= int(box[3]) {
      if stop && atom.atomic_load(stop) != 0 { return true }
      memset(delta, 0, bytes)
      mut int sy = 0
      while sy < 4 {
         def py = float(y) + (float(sy) + 0.5) * 0.25
         if radius > 0.0 {
            _fill_samples(delta, _stroke_events(paths, bounds, py, w, radius, round_cap), false)
         } else { _fill_samples(delta, _fill_events(paths, bounds, py, w), evenodd) }
         sy += 1
      }
      mut int cov = 0
      mut int x = int(box[0])
      while x <= int(box[2]) {
         cov += load64_i(delta, x * 8)
         def int off = (y * w + x) * 4
         if cov == 16 && alpha == 1.0 && !gradient {
            store8(out, r, off)
            store8(out, g, off + 1)
            store8(out, b, off + 2)
            store8(out, 255, off + 3)
         } elif cov > 0 { _paint_blend(out, off, color, alpha * float(cov) * 0.0625,float(x)+0.5,float(y)+0.5) }
         x += 1
      }
      y += 1
   }
   true
}

fn _draw_paths(any out, int w, int h, list paths, dict color, f64 opacity, str mode, f64 stroke_width=1.0, str fill_rule="nonzero", str stroke_linecap="butt", str stroke_linejoin="miter", ptr stop=0) any {
   def f64 ca = _color_alpha(color, opacity)
   if ca <= 0.0 || paths.len == 0 { return 0 }
   def evenodd = fill_rule == "evenodd"
   def f64 pad = mode == "stroke" ? stroke_width * 0.5 + 1.0 : 1.0
   def list b = _path_bounds(paths, pad, w, h)
   if int(b[2]) < int(b[0]) || int(b[3]) < int(b[1]) { return 0 }
   def list sub_bounds = _sub_path_bounds(paths)
   def radius = mode == "stroke" ? stroke_width * 0.5 : 0.0
   if _raster_rows(out, w, paths, sub_bounds, b, color, ca, evenodd, radius, stroke_linecap == "round", stop) { return 0 }
   mut int y = int(b[1])
   while y <= int(b[3]) {
      if stop && atom.atomic_load(stop) != 0 { return 0 }
      mut int x = int(b[0])
      while x <= int(b[2]) {
         mut int cov = 0
         mut int sy = 0
         while sy < 4 {
            mut int sx = 0
            while sx < 4 {
               def f64 px = float(x) + (float(sx) + 0.5) * 0.25
               def f64 py = float(y) + (float(sy) + 0.5) * 0.25
               if mode == "fill" {
                  if _winding_at(paths, sub_bounds, px, py, evenodd) != 0 { cov += 1 }
               } elif _stroke_hit(paths, sub_bounds, px, py, stroke_width, stroke_linecap, stroke_linejoin) {
                  cov += 1
               }
               sx += 1
            }
            sy += 1
         }
         if cov > 0 { _paint_blend(out, (y * w + x) * 4, color, ca * float(cov) * 0.0625,float(x)+0.5,float(y)+0.5) }
         x += 1
      }
      y += 1
   }
   0
}

fn _collect_defs(any node, dict defs) any {
   if !is_dict(node) { return 0 }
   def attrs = node.get("attr", dict())
   def id = to_str(attrs.get("id", ""))
   if id.len > 0 { defs[id] = node }
   def str name = str(str.lower(to_str(node.get("name", ""))))
   if name == "style" {
      def text = to_str(node.get("text", ""))
      if text.len > 0 {
         def css = _parse_css(text)
         if css.len > 0 {
            if defs.contains("__css__") {
               def existing = defs["__css__"]
               def ckeys = dict_keys(css)
               mut ci = 0
               while ci < ckeys.len {
                  existing[ckeys[ci]] = css[ckeys[ci]]
                  ci += 1
               }
            } else { defs["__css__"] = css }
         }
      }
      return 0
   }
   def children = node.get("children", [])
   mut i = 0
   while i < children.len {
      _collect_defs(children.get(i), defs)
      i += 1
   }
   0
}

fn _node_paths(str name, any attrs, f64 scale) list {
   if name == "path" {
      def raw_d = _attr(attrs, "d", "")
      def flat = _path_flatten(raw_d, scale)
      return flat
   }
   if name == "rect" {
      def x = _num(_attr(attrs, "x", 0.0), 0.0)
      def y = _num(_attr(attrs, "y", 0.0), 0.0)
      def w = _num(_attr(attrs, "width", 0.0), 0.0)
      def h = _num(_attr(attrs, "height", 0.0), 0.0)
      mut rx = _num(_attr(attrs, "rx", 0.0), 0.0)
      mut ry = _num(_attr(attrs, "ry", rx), rx)
      if rx == 0.0 && ry > 0.0 { rx = ry }
      return _rect_path(x, y, w, h, rx, ry, scale)
   }
   if name == "circle" { return _ellipse_path(_num(_attr(attrs, "cx", 0.0), 0.0), _num(_attr(attrs, "cy", 0.0), 0.0), _num(_attr(attrs, "r", 0.0), 0.0), _num(_attr(attrs, "r", 0.0), 0.0), scale) }
   if name == "ellipse" { return _ellipse_path(_num(_attr(attrs, "cx", 0.0), 0.0), _num(_attr(attrs, "cy", 0.0), 0.0), _num(_attr(attrs, "rx", 0.0), 0.0), _num(_attr(attrs, "ry", 0.0), 0.0), scale) }
   if name == "polygon" { return _points_path(_attr(attrs, "points", ""), true) }
   if name == "polyline" { return _points_path(_attr(attrs, "points", ""), false) }
   if name == "line" { return _line_path(_num(_attr(attrs, "x1", 0.0), 0.0), _num(_attr(attrs, "y1", 0.0), 0.0), _num(_attr(attrs, "x2", 0.0), 0.0), _num(_attr(attrs, "y2", 0.0), 0.0)) }
   []
}

def _CSS_INJECT_PROPS = ["fill", "stroke", "stroke-width", "fill-rule", "opacity", "fill-opacity", "stroke-opacity", "display", "color", "visibility", "stroke-linecap", "stroke-linejoin"]

fn _open_path_tag(str name) int {
   if name.len == 4 && load8(name, 0) == 108 && load8(name, 1) == 105 &&
   load8(name, 2) == 110 && load8(name, 3) == 101 { return 1 }
   if name.len == 8 && load8(name, 0) == 112 && load8(name, 1) == 111 &&
   load8(name, 2) == 108 && load8(name, 3) == 121 && load8(name, 4) == 108 &&
   load8(name, 5) == 105 && load8(name, 6) == 110 && load8(name, 7) == 101 {
      return 1
   }
   0
}

fn _alpha_bounds(any pixels,int w,int h) list {
   mut int x0=w,y0=h,x1=0,y1=0
   for y in range(h) { for x in range(w) {
         if load8(pixels,(y*w+x)*4+3)==0 { continue }
         if x<x0 { x0=x } if y<y0 { y0=y }
         if x+1>x1 { x1=x+1 } if y+1>y1 { y1=y+1 }
      } }
   [x0,y0,x1,y1]
}

fn _gaussian_axis(ptr source,ptr destination,int w,int h,f64 sigma,bool horizontal,ptr stop) {
   if sigma<0.001 { memcpy(destination,source,w*h*8) return }
   def int radius=min(1024,int(math.ceil(sigma*3.0)))
   def ptr weights=malloc((radius*2+1)*8)
   if !weights { memcpy(destination,source,w*h*8) return }
   defer { free(weights) }
   mut f64 total=0.0
   for k in range(-radius,radius+1) {
      def f64 value=math.exp(-float(k*k)/(2.0*sigma*sigma))
      store64_f64(weights,value,(k+radius)*8) total+=value
   }
   for k in range(radius*2+1) { store64_f64(weights,float(load64_f64(weights,k*8))/total,k*8) }
   for y in range(h) {
      if stop && atom.atomic_load(stop)!=0 { return }
      for x in range(w) {
         def int at=horizontal ? x : y,limit=horizontal ? w : h
         def int low=max(-radius,-at),high=min(radius,limit-1-at)
         mut f64 sum=0.0
         mut int k=low
         while k<=high {
            def int index=horizontal ? y*w+x+k : (y+k)*w+x
            sum+=float(load64_f64(source,index*8))*float(load64_f64(weights,(k+radius)*8))
            k+=1
         }
         store64_f64(destination,sum,(y*w+x)*8)
      }
   }
}

fn _alpha_at(ptr image,int w,int h,int x,int y) f64 {
   x<0 || y<0 || x>=w || y>=h ? 0.0 : float(load64_f64(image,(y*w+x)*8))
}

fn _drop_shadow(any pixels,int w,int h,dict attrs,list matrix,ptr stop) {
   def ptr alpha=malloc(w*h*8),scratch=malloc(w*h*8)
   if !alpha || !scratch { if alpha { free(alpha) } if scratch { free(scratch) } return }
   defer { free(alpha) free(scratch) }
   for i in range(w*h) { store64_f64(alpha,float(load8(pixels,i*4+3))/255.0,i*8) }
   def deviation=_number_list(attrs.get("stdDeviation","2"))
   def f64 sx=max(0.0,deviation.len>0 ? float(deviation[0]) : 2.0)
   def f64 sy=max(0.0,deviation.len>1 ? float(deviation[1]) : sx)
   _gaussian_axis(alpha,scratch,w,h,sx*math.sqrt(float(matrix[0])*float(matrix[0])+float(matrix[1])*float(matrix[1])),true,stop)
   if stop && atom.atomic_load(stop)!=0 { return }
   _gaussian_axis(scratch,alpha,w,h,sy*math.sqrt(float(matrix[2])*float(matrix[2])+float(matrix[3])*float(matrix[3])),false,stop)
   if stop && atom.atomic_load(stop)!=0 { return }
   def f64 dx=_num(_attr(attrs,"dx","2"),2.0)
   def f64 dy=_num(_attr(attrs,"dy","2"),2.0)
   def f64 ox=float(matrix[0])*dx+float(matrix[2])*dy,oy=float(matrix[1])*dx+float(matrix[3])*dy
   def color=_parse_color(_style_attr(attrs,"flood-color","black"))
   def f64 opacity=_opacity(_style_attr(attrs,"flood-opacity","1"))
   for y in range(h) {
      if stop && atom.atomic_load(stop)!=0 { return }
      for x in range(w) {
         def f64 px=float(x)-ox,py=float(y)-oy
         def int ix=int(math.floor(px)),iy=int(math.floor(py)),off=(y*w+x)*4
         def f64 tx=px-float(ix),ty=py-float(iy)
         def f64 blurred=(_alpha_at(alpha,w,h,ix,iy)*(1.0-tx)+_alpha_at(alpha,w,h,ix+1,iy)*tx)*(1.0-ty)+
         (_alpha_at(alpha,w,h,ix,iy+1)*(1.0-tx)+_alpha_at(alpha,w,h,ix+1,iy+1)*tx)*ty
         def f64 source_alpha=float(load8(pixels,off+3))/255.0
         def f64 shadow_alpha=_clamp01(blurred*opacity)*(1.0-source_alpha)
         def f64 combined=source_alpha+shadow_alpha
         if combined<=0.0 { continue }
         for channel in range(3) {
            def key=channel==0 ? "r" : (channel==1 ? "g" : "b")
            def f64 value=(float(load8(pixels,off+channel))*source_alpha+float(color[key])*shadow_alpha)/combined
            store8(pixels,int(value+0.5),off+channel)
         }
         store8(pixels,int(combined*255.0+0.5),off+3)
      }
   }
}

fn _filter_layer(any pixels,int w,int h,dict node,list matrix,ptr stop) {
   ;; feDropShadow chains consume the preceding result, including its alpha.
   ;; Blur only alpha, keep source color intact, then composite underneath.
   ;; Reference: https://www.w3.org/TR/filter-effects-1/#feDropShadowElement
   def bounds=_alpha_bounds(pixels,w,h)
   if float(bounds[2])<=float(bounds[0]) || float(bounds[3])<=float(bounds[1]) { return }
   for child in node.get("children",[]) {
      if stop && atom.atomic_load(stop)!=0 { return }
      if str.lower(to_str(child.get("name","")))=="fedropshadow" {
         _drop_shadow(pixels,w,h,child.get("attr",dict()),matrix,stop)
      }
   }
   def attrs=node.get("attr",dict())
   def f64 bw=float(bounds[2])-float(bounds[0]),bh=float(bounds[3])-float(bounds[1])
   mut f64 x0=0.0,y0=0.0,x1=float(w),y1=float(h)
   if str.lower(to_str(attrs.get("filterUnits","objectBoundingBox")))!="userspaceonuse" {
      x0=float(bounds[0])+_gradient_coord(attrs.get("x","-10%"),1.0,-0.1)*bw
      y0=float(bounds[1])+_gradient_coord(attrs.get("y","-10%"),1.0,-0.1)*bh
      x1=x0+_gradient_coord(attrs.get("width","120%"),1.0,1.2)*bw
      y1=y0+_gradient_coord(attrs.get("height","120%"),1.0,1.2)*bh
   }
   for y in range(h) {
      if stop && atom.atomic_load(stop)!=0 { return }
      for x in range(w) {
         if float(x)+0.5<x0 || float(x)+0.5>=x1 || float(y)+0.5<y0 || float(y)+0.5>=y1 { store32(pixels,0,(y*w+x)*4) }
      }
   }
}

fn _clip_shapes(any mask,int w,int h,dict node,list matrix,dict defs,int depth,ptr stop) {
   if depth>16 || (stop && atom.atomic_load(stop)!=0) { return }
   def attrs=node.get("attr",dict()),name=str.lower(to_str(node.get("name","")))
   def transform=_mat_mul(matrix,_transform_matrix(attrs.get("transform","")))
   if name=="use" {
      def href=to_str(attrs.get("href",attrs.get("xlink:href","")))
      def id=str.startswith(href,"#") ? str.str_slice(href,1,href.len) : ""
      if defs.contains(id) { _clip_shapes(mask,w,h,defs[id],_mat_mul(transform,_mat_translate(_num(_attr(attrs,"x","0")),_num(_attr(attrs,"y","0")))),defs,depth+1,stop) }
      return
   }
   def scale=max(math.abs(float(transform[0]))+math.abs(float(transform[1])),math.abs(float(transform[2]))+math.abs(float(transform[3])))
   def paths=_node_paths(name,attrs,scale)
   if paths.len>0 { _draw_paths(mask,w,h,_apply_path(paths,transform),_rgba(255,255,255),1.0,"fill",1.0,to_str(_style_attr(attrs,"clip-rule","nonzero")),"butt","miter",stop) }
   for child in node.get("children",[]) { _clip_shapes(mask,w,h,child,transform,defs,depth+1,stop) }
}

fn _clip_layer(any pixels,int w,int h,dict clip,list matrix,dict defs,ptr stop) {
   def ptr mask=malloc(w*h*4)
   if !mask { return }
   defer { free(mask) }
   memset(mask,0,w*h*4)
   mut transform=matrix
   if str.lower(to_str(clip.get("attr",dict()).get("clipPathUnits","userSpaceOnUse")))=="objectboundingbox" {
      def b=_alpha_bounds(pixels,w,h)
      transform=[float(b[2])-float(b[0]),0.0,0.0,float(b[3])-float(b[1]),float(b[0]),float(b[1])]
   }
   _clip_shapes(mask,w,h,clip,transform,defs,0,stop)
   if stop && atom.atomic_load(stop)!=0 { return }
   for y in range(h) {
      if stop && atom.atomic_load(stop)!=0 { return }
      for x in range(w) {
         def int i=y*w+x
         def int a=(int(load8(pixels,i*4+3))*int(load8(mask,i*4+3))+127)/255
         if a==0 { store32(pixels,0,i*4) } else { store8(pixels,a,i*4+3) }
      }
   }
}

fn _draw_node(any out, int w, int h, any node, dict state, dict defs, int depth=0, ptr stop=0, bool effects=true) any {
   if stop && atom.atomic_load(stop) != 0 { return 0 }
   if !is_dict(node) || depth > 16 { return 0 }
   def name = str.lower(to_str(node.get("name", "")))
   if name == "defs" || name == "lineargradient" || name == "radialgradient" || name == "clippath" || name == "filter" || name == "mask" || name == "style" { return 0 }
   def attrs_raw = node.get("attr", dict())
   def class_str = to_str(attrs_raw.get("class", ""))
   mut attrs = attrs_raw
   if class_str.len > 0 && defs.contains("__css__") {
      attrs = is_dict(attrs_raw) ? dict_api.dict_clone(attrs_raw) : dict()
      def css = defs["__css__"]
      def classes = str.split(class_str, " ")
      mut ci = 0
      while ci < classes.len {
         def cls = str.strip(to_str(classes[ci]))
         if cls.len > 0 {
            def props = _css_class_props(css, cls)
            if props.len > 0 {
               mut pi = 0
               while pi < _CSS_INJECT_PROPS.len {
                  def pk = _CSS_INJECT_PROPS[pi]
                  if props.contains(pk) && !_style_attr(attrs, pk, 0) { attrs[pk] = to_str(props[pk]) }
                  pi += 1
               }
            }
         }
         ci += 1
      }
   }
   if to_str(_style_attr(attrs, "display", "")) == "none" { return 0 }
   def st = _state_child(state, attrs)
   if effects {
      def filter_id=_paint_url_id(_style_attr(attrs,"filter",""))
      def clip_id=_paint_url_id(_style_attr(attrs,"clip-path",""))
      def has_filter=filter_id.len>0 && defs.contains(filter_id)
      def has_clip=clip_id.len>0 && defs.contains(clip_id)
      if has_filter || has_clip {
         def ptr layer=malloc(w*h*4)
         if !layer { return 0 }
         defer { free(layer) }
         memset(layer,0,w*h*4)
         _draw_node(layer,w,h,node,state,defs,depth,stop,false)
         if stop && atom.atomic_load(stop)!=0 { return 0 }
         if has_filter { _filter_layer(layer,w,h,defs[filter_id],st["transform"],stop) }
         if stop && atom.atomic_load(stop)!=0 { return 0 }
         if has_clip { _clip_layer(layer,w,h,defs[clip_id],st["transform"],defs,stop) }
         if stop && atom.atomic_load(stop)!=0 { return 0 }
         for y in range(h) {
            if stop && atom.atomic_load(stop)!=0 { return 0 }
            for x in range(w) {
               def int at=(y*w+x)*4,a=load8(layer,at+3)
               if a>0 { _blend_channels(out,at,float(load8(layer,at)),float(load8(layer,at+1)),float(load8(layer,at+2)),float(a)/255.0) }
            }
         }
         return 0
      }
   }
   if name == "use" {
      mut href = to_str(attrs.get("xlink:href", attrs.get("href", "")))
      if str.startswith(href, "#") { href = str.str_slice(href, 1, href.len) }
      if defs.contains(href) {
         mut use_state = dict_api.dict_clone(st)
         def tx = _num(_attr(attrs, "x", "0"), 0.0)
         def ty = _num(_attr(attrs, "y", "0"), 0.0)
         if tx != 0.0 || ty != 0.0 { use_state["transform"] = _mat_mul(use_state.get("transform", _mat_identity()), _mat_translate(tx, ty)) }
         _draw_node(out, w, h, defs[href], use_state, defs, depth + 1, stop)
      }
      return 0
   }
   def vis = to_str(st.get("visibility", "visible"))
   if vis == "hidden" || vis == "collapse" { return 0 }
   def matrix = st.get("transform", _mat_identity())
   mut pixel_scale = 0.0
   if w > 64 || h > 64 {
      pixel_scale = max(math.abs(float(matrix[0])) + math.abs(float(matrix[1])),
         math.abs(float(matrix[2])) + math.abs(float(matrix[3])))
   }
   def raw_paths = _node_paths(name, attrs, pixel_scale)
   if raw_paths.len > 0 {
      def paths = _apply_path(raw_paths, matrix)
      def opacity = float(st.get("opacity", 1.0))
      mut fill = st.get("fill", _rgba_none())
      def fill_url = st.get("_fill_url", 0)
      if fill_url {
         def gc = _gradient_paint(defs, fill_url,matrix,raw_paths)
         if is_dict(gc) { gc["a"]=float(gc.get("a",1.0))*float(fill.get("a",1.0)) fill = gc }
      } else {
         def fill_raw = _style_attr(attrs, "fill", 0)
         if fill_raw && str.startswith(str.lower(str.strip(to_str(fill_raw))), "url(") {
            def gc = _gradient_paint(defs, fill_raw,matrix,raw_paths)
            if is_dict(gc) { gc["a"]=float(gc.get("a",1.0))*float(fill.get("a",1.0)) fill = gc }
         }
      }
      if _color_alpha(fill, opacity) > 0.0 {
         if _open_path_tag(name) == 0 {
            if !fill.get("contextual", false) { defs["__fixed_paint"] = true }
            _draw_paths(out, w, h, paths, fill, opacity, "fill", 1.0, to_str(st.get("fill_rule", "nonzero")), "butt", "miter", stop)
         }
      }
      mut stroke = st.get("stroke", _rgba_none())
      def stroke_url = st.get("_stroke_url", 0)
      if stroke_url {
         def gc = _gradient_paint(defs, stroke_url,matrix,raw_paths)
         if is_dict(gc) { gc["a"]=float(gc.get("a",1.0))*float(stroke.get("a",1.0)) stroke = gc }
      } else {
         def stroke_raw = _style_attr(attrs, "stroke", 0)
         if stroke_raw && str.startswith(str.lower(str.strip(to_str(stroke_raw))), "url(") {
            def gc = _gradient_paint(defs, stroke_raw,matrix,raw_paths)
            if is_dict(gc) { gc["a"]=float(gc.get("a",1.0))*float(stroke.get("a",1.0)) stroke = gc }
         }
      }
      if _color_alpha(stroke, opacity) > 0.0 {
         if !stroke.get("contextual", false) { defs["__fixed_paint"] = true }
         def m = st.get("transform", _mat_identity())
         def scale = max(math.sqrt(float(m[0]) * float(m[0]) + float(m[1]) * float(m[1])), math.sqrt(float(m[2]) * float(m[2]) + float(m[3]) * float(m[3])))
         _draw_paths(out, w, h, paths, stroke, opacity, "stroke", max(0.5, float(st.get("stroke_width", 1.0)) * scale), "nonzero", to_str(st.get("stroke_linecap", "butt")), to_str(st.get("stroke_linejoin", "miter")), stop)
      }
   }
   def children = node.get("children", [])
   mut i = 0
   while i < children.len {
      _draw_node(out, w, h, children.get(i), st, defs, depth + 1, stop)
      i += 1
   }
   0
}

fn _svg_min_raster() int {
   mut target = 256.0
   def raw = os.env("NY_SVG_MIN_RASTER")
   if raw {
      target = _num(raw, target)
      if target < 16.0 { target = 16.0 } elif target > 1024.0 { target = 1024.0 }
   }
   int(target + 0.5)
}

fn _viewport(any root) list {
   def attrs = root.get("attr", dict())
   def parse_w = _num(attrs.get("width", ""), 0.0)
   def parse_h = _num(attrs.get("height", ""), 0.0)
   def vb_raw = attrs.get("viewBox", attrs.get("viewbox", ""))
   def vb = _number_list(vb_raw)
   if vb.len >= 4 {
      def vbw = max(1.0, float(vb[2]))
      def vbh = max(1.0, float(vb[3]))
      def width = parse_w > 0.0 ? max(1.0, parse_w) : vbw
      def height = parse_h > 0.0 ? max(1.0, parse_h) : vbh
      return [float(vb[0]), float(vb[1]), vbw, vbh, width, height]
   }
   def width = parse_w > 0.0 ? max(1.0, parse_w) : 64.0
   def height = parse_h > 0.0 ? max(1.0, parse_h) : width
   [0.0, 0.0, width, height, width, height]
}

fn _decode_root(any root, int raster_size=0, ptr stop=0, bool exact_size=false) any {
   if !is_dict(root) || str(str.lower(to_str(root.get("name", "")))) != "svg" {
      _svg_set_error("missing <svg> root")
      return 0
   }
   def vp = _viewport(root)
   ;; Images retain the historical minimum raster size. Toolbar sprites opt
   ;; into exact physical pixels to avoid filtering a 16px mask down to
   ;; 11/12/14px at compact DPI scales.
   def int min_raster = raster_size > 0 ? int(max(exact_size ? 1 : 16, min(1024, raster_size))) : _svg_min_raster()
   def src_w = float(vp[4])
   def src_h = float(vp[5])
   def scale = float(min_raster) / max(src_w, src_h)
   def int out_w = int(max(1, int(src_w * scale + 0.5)))
   def int out_h = int(max(1, int(src_h * scale + 0.5)))
   def int byte_count = out_w * out_h * 4
   mut cleanup = [0]
   defer { if cleanup[0] { free(cleanup[0]) } }
   def ptr = malloc(byte_count + 32)
   if !ptr {
      _svg_set_error("out of memory allocating SVG raster")
      return 0
   }
   cleanup[0] = ptr
   memset(ptr, 0, byte_count)
   mut defs = dict(32)
   _collect_defs(root, defs)
   defs["__viewport_w"]=float(vp[2])
   defs["__viewport_h"]=float(vp[3])
   mut root_color = 0
   if defs.contains("__css__") {
      def css_rules = defs["__css__"]
      def root_sel = css_rules.get(":root", 0)
      if is_dict(root_sel) && root_sel.contains("color") {
         root_color = _parse_color(root_sel["color"], 0)
      }
   }
   def base = _mat_mul(_mat_scale(float(out_w) / float(vp[2]), float(out_h) / float(vp[3])), _mat_translate(0.0 - float(vp[0]), 0.0 - float(vp[1])))
   def rs = _state_root(base)
   if is_dict(root_color) {
      rs["color"] = root_color
      if !_style_attr(root.get("attr", dict()), "fill", 0) { rs["fill"] = root_color }
   }
   _draw_node(ptr, out_w, out_h, root, rs, defs, 0, stop)
   if stop && atom.atomic_load(stop) != 0 { return 0 }
   def rgba = init_str(ptr, byte_count)
   cleanup[0] = 0
   _svg_last_error = ""
   ;; A plain currentColor drawing can be tinted at submission. A single
   ;; authored paint, including an inherited color, keeps the artwork intact.
   {"data": rgba, "width": out_w, "height": out_h, "channels": 4, "tintable": !defs.contains("__fixed_paint")}
}

fn decode(any data, any _source_path="", int raster_size=0, ptr stop=0, bool exact_size=false) any {
   "Decodes SVG bytes through the native Ny rasterizer."
   if !_looks_like_svg(data) {
      _svg_set_error("input does not look like SVG")
      return 0
   }
   def root = _parse_svg_tree(data)
   if !root {
      _svg_set_error("SVG XML parse failed")
      return 0
   }
   _decode_root(root, raster_size, stop, exact_size)
}

fn load_path(any path, int raster_size=0, bool exact_size=false) any {
   "Loads and decodes an SVG file through the native Ny rasterizer."
   if !is_str(path) || path.len == 0 || !os.file_exists(path) {
      _svg_set_error("SVG path not found: " + to_str(path))
      return 0
   }
   def r = os.file_read(path)
   if !is_ok(r) {
      _svg_set_error("failed to read SVG path: " + to_str(path))
      return 0
   }
   decode(unwrap(r), path, raster_size, 0, exact_size)
}
