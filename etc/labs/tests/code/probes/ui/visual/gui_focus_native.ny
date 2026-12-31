;; Native Vulkan control focus oracle. Compare actual rasterized frames, not
;; command colors. Run with an isolated XDG_CONFIG_HOME and NY_UI_BACKEND=none.
use core
use core.math (pow,min,max)
use core.common as common
use core.math.parse.img as image
use core.os.render.viewer.interface.toolkit.theme as appearance
use core.os.render as gfx
use core.os.render.viewer as viewer
use core.os.render.viewer.interface.toolkit.gui as gui
use core.os.render.window.consts

def int W=800,H=460
def controls=["button","small","icon","row","choice","radio","switch","slider","number","combo","text","title","knob","fader","tab","tree","header"]

fn control_id(str control) str {
   "w::target"+(control=="tab" ? "#tab0" : control=="tree" ? "#tree" : control=="header" ? "#header" : "")
}

fn lin(f64 c) f64 { c<=0.04045 ? c/12.92 : pow((c+0.055)/1.055,2.4) }

fn lum(any p,int o) f64 {
   0.2126*lin(float(load8(p,o))/255.0)+0.7152*lin(float(load8(p,o+1))/255.0)+0.0722*lin(float(load8(p,o+2))/255.0)
}

@effects(all)
fn draw(str control,bool focus,bool disabled=false,str expected_title="") list {
   gui.clear_focus()
   gui.prepare_input(0,float(W),float(H))
   assert(gfx.begin_frame_clear(gui.theme_color("bg_canvas")),"begin native frame")
   gfx.set_ortho_2d(0.0,float(W),float(H),0.0)
   gui.begin_frame(0,0,float(W),float(H))
   assert(gui.begin_window("w","Controls",16.0,12.0,768.0,436.0,{"closable":false,"movable":false,"resizable":false}),"window")
   if focus { assert(gui.request_focus(control_id(control)),"focus request") }
   if disabled { gui.begin_disabled() }
   if control=="button" { _=gui.button("target","Action",220.0,gui.scale()*30.0) }
   elif control=="small" { _=gui.small_button("target","Action",220.0,gui.scale()*26.0) }
   elif control=="icon" { _=gui.icon_button("target",-1,"Selected",220.0,gui.scale()*30.0,true) }
   elif control=="row" { _=gui.selectable_file("target","Selected",true,220.0,gui.scale()*28.0) }
   elif control=="choice" { _=gui.checkbox("target","Checked",true) }
   elif control=="radio" { _=gui.radio_button("target","Selected",true) }
   elif control=="switch" { _=gui.toggle("target","Enabled",true) }
   elif control=="slider" { _=gui.slider_float("target","Value",0.5,0.0,1.0,220.0) }
   elif control=="number" { _=gui.drag_float("target","",0.15,0.01,-1.0,1.0,2,220.0) }
   elif control=="combo" { _=gui.combo_box("target","",["First","Second"],0,220.0) }
   elif control=="text" { _=gui.input_text("target","","","value",220.0) }
   elif control=="title" {
      def value=gui.title_input_text("target","","Search",220.0)
      assert(value==expected_title,"title field value")
   }
   elif control=="knob" { _=gui.knob("target","Gain",0.5) }
   elif control=="fader" { _=gui.fader("target","Level",0.5,0.0,1.0,100.0) }
   elif control=="tab" { _=gui.tab_strip("target",["First","Second"],0,400.0) }
   elif control=="tree" { _=gui.tree_node("target","Selected",false,true,true) }
   elif control=="header" { _=gui.collapsing_header("target","Expand",false) }
   if disabled { gui.end_disabled() }
   def r=gui.last_item_rect()
   def id=gui.focused_id()
   if focus && !disabled { assert(id==control_id(control),"focused control "+control+" got "+id) }
   if disabled { assert(id!=control_id(control),"disabled field cannot own focus") }
   gui.end_window()
   gui.end_frame()
   gfx.request_frame_capture()
   assert(gfx.end_frame(),"submit native frame")
   def fb=gfx.read_framebuffer()
   def ptr p=gfx._snapshot_data_ptr(fb.get("data",0))
   assert(p && int(fb.get("width"))==W && int(fb.get("height"))==H,"native framebuffer")
   def data=bytes(W*H*4)
   memcpy(__ffi_untag_ptr(data),p,data.len)
   free(p)
   if control=="button" && gui.scale()==0.75 && gui.theme()=="Midnight Violet" {
      assert(is_ok(image.save({"width":W,"height":H,"channels":4,"data":data},common.env_trim("NY_FOCUS_PROOF_DIR")+(focus ? "/focused.png" : "/unfocused.png"))),"proof PNG")
   }
   [data,r]
}

@effects(all)
fn compare(str name,str control,f64 scale,list a,list b) {
   def p=a.get(0),q=b.get(0)
   def r=b.get(1)
   def int l=max(0,int(r.get(0))-8), t=max(0,int(r.get(1))-8), rr=min(W-1,int(float(r.get(0))+float(r.get(2)))+8), bb=min(H-1,int(float(r.get(1))+float(r.get(3)))+8)
   mut int changes=0, pairs=0
   mut f64 worst=0.0
   mut int y=t
   while y<bb {
      mut bool previous=false
      mut int x=l
      while x<rr {
         def int off=(y*W+x)*4
         x+=1
         if (load32(p,off)&0xffffff)==(load32(q,off)&0xffffff) { previous=false continue }
         def f64 la=lum(p,off)+0.05, lb=lum(q,off)+0.05
         def f64 cr=max(la,lb)/min(la,lb)
         def bool contrast=cr>=3.0
         if contrast { changes+=1 if previous { pairs+=1 } }
         previous=contrast
         worst=max(worst,cr)
      }
      y+=1
   }
   print([name,scale,control,"contrast-pixels",changes,"adjacent",pairs,"max-ratio",worst])
   assert(changes>=8 && pairs>=2,name+" "+control+" focus ring at "+to_str(scale))
}

assert(gfx.set_backend_type(gfx.BACKEND_VK) && gfx.init_window(W,H,"Native focus palette oracle",0,false,false,1),"real Vulkan")
assert(gfx.get_active_backend()==int(gfx.BACKEND_VK),"no mock fallback")
defer { gfx.shutdown() }
gui.reset_state()
gui.set_enabled(true)
gui.set_headless_input(true)
def out=common.env_trim("NY_FOCUS_PROOF_DIR")
assert(out!="","isolated evidence directory")
def path=out+"/custom.json"
assert(gui.set_theme("Midnight Violet"),"initial")
assert(gui.set_theme_color("accent",gui.theme_color("surface")) && gui.save_theme_file(path),"low-contrast custom export")
mut int cases=0
for name in appearance.names().append("Imported custom") {
   if name=="Imported custom" { assert(gui.load_theme_file(path),"import custom") }
   else { assert(gui.set_theme(name),"switch theme") }
   for scale in [0.75,1.0,2.0,3.0] {
      gui.set_scale(scale)
      def body=gfx.font_load_first(viewer.FONT_CANDIDATES,int(15.0*scale+0.5))
      gui.set_fonts(body,body,body)
      for control in controls {
         ;; A 3x tall fader cannot fit the body of this window. A 2x fader
         ;; and all other controls are tested at every supported scale.
         if scale==3.0 && control=="fader" { continue }
         gui.reset_state()
         def a=draw(control,false), b=draw(control,true)
         compare(name,control,scale,a,b)
         cases+=1
      }
      gui.reset_state()
      def d=draw("title",true,true)
   }
}

assert(gui.reset_theme() && gui.theme()==appearance.default_name(),"reset imported theme")
assert((gui.theme_color_u32("accent")&0xffffff)==0xffa0b6,"reset restores built-in colors")
gui.reset_state()
gui.set_scale(1.0)
_=draw("title",false)
assert(gui.accessibility_action("w::target","set_value","title search"),"title field advertises set_value")
_=draw("title",false,false,"title search")
assert(gui.focused_id()=="w::target","title value action focuses field")
print("NATIVE-FOCUS-PIXELS-OK cases="+to_str(cases))
