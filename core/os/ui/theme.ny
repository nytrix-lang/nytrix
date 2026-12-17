;; Built-in sRGB primitives are expanded only when the user changes themes.
module core.os.ui.theme(default_name,names,index,palette,light_canvas,axis_color,syntax_palette,preferred,remember)
use core
use core.common as common
use core.os (file_read,file_write)
use core.os.fs as fs
use core.os.path as path
use core.str as str

fn default_name() str { names[0] }
def list names=["Midnight Violet","Obsidian Slate","Graphite Studio","Nordic Frost","Daylight Studio"]

fn index(str name) int {
   if name=="dark" { return 0 }
   if name=="light" { return 4 }
   mut i=0
   while i<names.len {
      if name==names[i] { return i }
      i+=1
   }
   -1
}

fn _rgb(int value) list {
   [float((value>>16)&255)/255.0,float((value>>8)&255)/255.0,float(value&255)/255.0,1.0]
}

fn light_canvas(list canvas) bool {
   "Use all three sRGB channels so an imported canvas need not be neutral."
   float(canvas.get(0,0.0))*0.2126 + float(canvas.get(1,0.0))*0.7152 + float(canvas.get(2,0.0))*0.0722 >= 0.5
}

fn axis_color(int axis,bool light,f64 alpha=1.0) list {
   "Conventional X, Y and Z hues with a light-surface contrast variant."
   def int rgb=light ? (axis==0 ? 0x9a2734 : (axis==1 ? 0x176329 : 0x1b53a8)) :
   (axis==0 ? 0xff615b : (axis==1 ? 0x71dc71 : 0x77a5ff))
   def list color=_rgb(rgb)
   color[3]=alpha
   color
}

fn syntax_palette(list canvas) dict {
   "Resolve code and diagnostic colors once for the current canvas."
   def light=light_canvas(canvas)
   {
      "cyan":_rgb(light ? 0x0f4d73 : 0x8ccfff),
      "keyword":_rgb(light ? 0x582b86 : 0xc099ff),
      "type":_rgb(light ? 0x01574c : 0x8bd9cf),
      "string":_rgb(light ? 0x325714 : 0xc5dba3),
      "number":_rgb(light ? 0x763d03 : 0xf0b788),
      "func":_rgb(light ? 0x0e477e : 0x98caff),
      "operator":_rgb(light ? 0x154c55 : 0x97d3df),
      "preproc":_rgb(light ? 0x7a2a72 : 0xfca7ea),
      "property":_rgb(light ? 0x6c4100 : 0xffc777),
      "param":_rgb(light ? 0x842c3d : 0xff98a4),
      "diag_info":_rgb(light ? 0x124e7e : 0x6bb8ff),
      "match":_rgb(light ? 0xffdc8a : 0xf5c27c)
   }
}

fn _roles(list surfaces,list ink,list signals,bool light) dict {
   ;; Stable component names keep version 1 theme files and overrides usable.
   {"bg_canvas":_rgb(surfaces[0]),"window":_rgb(surfaces[1]),"header":_rgb(surfaces[2]),
      "surface":_rgb(surfaces[3]),"popup":_rgb(surfaces[4]),"surface_hover":_rgb(surfaces[5]),
      "surface_active":_rgb(surfaces[6]),"press":_rgb(surfaces[7]),
      "text":_rgb(ink[0]),"text_dim":_rgb(ink[1]),"text_faint":_rgb(ink[2]),
      "accent":_rgb(signals[0]),"ok":_rgb(signals[1]),"warn":_rgb(signals[2]),"danger":_rgb(signals[3]),
      "border":light ? [0.0,0.0,0.0,0.09] : [1.0,1.0,1.0,0.08]}
}

fn palette(str name) dict {
   def i=index(name)
   if i==0 {
      return _roles([0x110f17,0x191720,0x211e2a,0x2b2836,0x363243,0x393348,0x453b5a,0x493c64],
         [0xeeeaf6,0xd6d3e6,0xb5aec7],[0xb6a0ff,0x88daa6,0xf5c27c,0xff929f],false)
   }
   if i==1 {
      return _roles([0x0e151b,0x151f26,0x1d2931,0x26343e,0x303f4a,0x30414d,0x364853,0x284944],
         [0xe6eff0,0xbdcdd4,0xabbec8],[0x77d4c7,0x81d8a1,0xf2ab6b,0xff918a],false)
   }
   if i==2 {
      return _roles([0x141416,0x1e1e21,0x29292c,0x343438,0x3f3f44,0x414146,0x4b4846,0x534133],
         [0xf0eee9,0xcfcac4,0xc2bdb8],[0xeeb47b,0x8dd79e,0xf2cc72,0xff9595],false)
   }
   if i==3 {
      return _roles([0x111722,0x192331,0x222e3f,0x2a394b,0x344458,0x33465a,0x3b4e65,0x2f4d66],
         [0xeaf0f8,0xc6d7eb,0xb7c9df],[0x94cfff,0x87dcc0,0xf6c783,0xff9fa9],false)
   }
   if i==4 {
      return _roles([0xcad5de,0xd5dfe6,0xdfe7ed,0xecf1f5,0xf8fafb,0xdce9ee,0xc3dce4,0xbcd8dd],
         [0x182631,0x354857,0x40515f],[0x00616b,0x146139,0x824700,0x9e2938],true)
   }
   dict(0)
}

fn preferred() str {
   def forced=common.env_trim("NY_UI_THEME")
   if index(forced)>=0 { return forced }
   match file_read(path.config_dir()+"/nytrix/ui-theme.txt") {
      ok(data) -> {
         def name=str.strip(to_str(data))
         if index(name)>=0 { return name }
      }
      err(_) -> {}
   }
   default_name()
}

fn _ensure_dir(str dir) bool {
   if fs.is_dir(dir) { return true }
   def parent = path.dirname(dir)
   if parent == dir || !_ensure_dir(parent) { return false }
   _ = fs.make_dir(dir)
   fs.is_dir(dir)
}

fn remember(str name) bool {
   if index(name)<0 { return false }
   def dir=path.config_dir()+"/nytrix"
   if !_ensure_dir(dir) { return false }
   match file_write(dir+"/ui-theme.txt",name) {
      ok(_) -> true
      err(_) -> false
   }
}
