;; Real Vulkan spinner evidence, including packet playback, popup replay,
;; raster glyph coverage and motion. Run in an isolated display with
;; NY_UI_RENDER_FALLBACK=0 and NY_SPINNER_PROOF set to an output directory.
use core
use core.common as common
use core.math (min,max,abs)
use core.math.parse.img as image
use core.os.render as gfx
use core.os.render.viewer.graphics.assets.viewer as assets
use core.os.render.viewer.base.host.batch as batch
use core.os.render.viewer.interface.toolkit.gui as gui
use core.os.render.viewer.interface.toolkit.spinner as spinner
use core.os.render.viewer.interface.toolkit.spinners.catalog as catalog
use core.os.render.viewer.interface.toolkit.spinners.paint as sp
use core.os.render.viewer.interface.toolkit.spinners.painter as painter

@noinline
@effects(all)
fn capture(ptr out,int w,int h) {
   def dict fb=gfx.read_framebuffer()
   def ptr p=gfx._snapshot_data_ptr(fb.get("data",0))
   assert(p && int(fb.get("width"))==w && int(fb.get("height"))==h,"actual native framebuffer")
   memcpy(out,p,w*h*4)
   free(p)
}

@noinline
@effects(all)
fn save(ptr pixels,int w,int h,str name) {
   def str dir=common.env_trim("NY_SPINNER_PROOF")
   if dir!="" {
      def str path=dir+"/"+name+".png"
      def data=bytes(w*h*4)
      memcpy(__ffi_untag_ptr(data),pixels,w*h*4)
      def any result=image.save({"width":w,"height":h,"channels":4,"data":data},path)
      if !is_ok(result) { print(["SAVE-ERROR",path,result,data.len,w,h]) }
      assert(is_ok(result),"save "+name)
   }
}

@noinline
@effects(all)
fn pixel(ptr data,int w,int x,int y) int {
   load32(data,(y*w+x)*4)&0xffffff
}

@noinline
@effects(all)
fn region_ink(ptr p,int w,int h,list r,int channel) int {
   mut int n=0
   def int left=int(max(0,int(r[0]))),right=int(min(w,int(float(r[0])+float(r[2]))))
   def int top=int(max(0,int(r[1]))),bottom=int(min(h,int(float(r[1])+float(r[3]))))
   mut int y=top
   while y<bottom {
      mut int x=left
      while x<right {
         def int at=(y*w+x)*4
         def int red=load8(p,at)&255,green=load8(p,at+1)&255,blue=load8(p,at+2)&255
         if channel==0 && green>110 && green>red+45 && green>blue+45 { n+=1 }
         elif channel==1 && red>125 && green>100 && blue<red-45 && blue<green-45 { n+=1 }
         elif channel==2 && red>120 && blue>120 && green<red-45 && green<blue-45 { n+=1 }
         x+=1
      }
      y+=1
   }
   n
}

@noinline
@effects(all)
fn difference(ptr pa,ptr pb,int w,int h,list r) int {
   mut int changed=0
   def int left=int(max(0,int(r[0]))),right=int(min(w,int(float(r[0])+float(r[2]))))
   def int top=int(max(0,int(r[1]))),bottom=int(min(h,int(float(r[1])+float(r[3]))))
   mut int y=top
   while y<bottom {
      mut int x=left
      while x<right {
         def int at=(y*w+x)*4
         if (load32(pa,at)&0xffffff)!=(load32(pb,at)&0xffffff) { changed+=1 }
         x+=1
      }
      y+=1
   }
   changed
}

@noinline
@effects(all)
fn glyph_check(int font) {
   assert(gfx.font_prepare(font,"AI")>0,"prime actual glyphs")
   def list row=catalog.lookup("SpinnerAsciiSymbolPoints")
   mut list counts=[]
   for ch in ["A","I"] {
      def dict opts={"text":ch,"radius":28.0,"thickness":1.0,"speed":1.0}
      spinner._font_options(opts,row,font,1.0,0.0)
      def dict pixels=opts.get("glyph_pixels",{})
      assert(pixels.contains(ch),"native glyph bitmap "+ch)
      def list rows=pixels[ch]
      mut int solid=0,partial=0,expected=0
      for raw in rows {
         def list scan=raw
         for alpha in scan {
            def f64 a=float(alpha)
            if a>0.0 { solid+=1 }
            if a>0.0 && a<1.0 { partial+=1 }
            if a*128.0>=0.5 { expected+=1 }
            if a*255.0>=0.5 { expected+=1 }
         }
      }
      assert(solid>4 && partial>0,"raster coverage has real antialiased glyph "+ch)
      def dict c=spinner.sample("SpinnerAsciiSymbolPoints",0.0,opts)
      def list cmds=c["commands"]
      assert(bool(c["ok"]) && !c.contains("missing_glyph_pixels") && cmds.len==expected,"dot commands derived from glyph coverage")
      ;; Different glyphs can have the same number of covered texels.
      ;; Compare their actual coverage matrices rather than that count.
      counts=counts.append(to_str(rows))
      print("GLYPH "+ch+" covered="+to_str(solid)+" fractional="+to_str(partial)+" commands="+to_str(cmds.len))
   }
   assert(counts[0]!=counts[1],"distinct glyphs have distinct coverage")
}

@noinline
@effects(all)
fn begin(int w,int h,int font,bool packet) {
   batch.set_packet_recording(packet)
   gui.prepare_input(0,float(w),float(h))
   if packet {
      batch.queue_begin_frame(gui.theme_color("window"))
      batch.queue_ortho(0.0,float(w),float(h),0.0)
   } else {
      assert(gfx.begin_frame_clear(gui.theme_color("window")),"native begin")
      gfx.set_ortho_2d(0.0,float(w),float(h),0.0)
   }
   gui.begin_frame(0,font,float(w),float(h),0.1)
   assert(gui.begin_window("spinner-proof","",0.0,0.0,float(w),float(h),{"titlebar":false,"pinned":true,"scrollable":true,"movable":false,"resizable":false}),"proof window")
}

@noinline
@effects(all)
fn finish(ptr out,int w,int h,bool packet) {
   gui.end_window()
   gui.end_frame()
   if packet {
      batch.queue_frame_capture()
      batch.queue_end_frame()
      def list p=batch.take_frame()
      assert(batch.draw_frame(p)>0,"retained Vulkan frame packet")
      batch.release_frame(p)
      batch.set_packet_recording(false)
   } else {
      gfx.request_frame_capture()
      assert(gfx.end_frame(),"native present")
   }
   capture(out,w,h)
}

@noinline
@effects(all)
fn gallery_frame(int w,int h,int font,dict state,ptr out,bool packet) {
   begin(w,h,font,packet)
   spinner.draw_demo(state)
   finish(out,w,h,packet)
}

@noinline
@effects(all)
fn pose(list r,int font,bool perspective,int color) {
   def dict c=sp.context(30.0,0.0)
   c["scale"]=1.0
   sp.text(c,0.0,0.0,"VULKAN",19.0,color,0.32,1.1,0.85,[0.0,0.0],perspective ? [0.26,0.5,0.3,100.0] : [])
   assert(painter.paint(c,r,font),"actual transformed native text")
}

@noinline
@effects(all)
fn proof_frame(int w,int h,int font,dict info,ptr out,bool packet,bool moving,bool fixed_time,bool popup) {
   begin(w,h,font,packet)
   def f64 cell=min(150.0,(gui.remaining_w()-8.0)*0.5)
   gui.text("Actual glyph coverage")
   gui.layout_row([cell,cell],8.0)
   assert(spinner.draw("glyph-A","SpinnerAsciiSymbolPoints",{"text":"A","radius":28.0,"thickness":1.1,"time":0.0,"color":0xff40ff40},"",cell,80.0),"ASCII A")
   info["a"]=gui.last_item_rect()
   assert(spinner.draw("glyph-I","SpinnerAsciiSymbolPoints",{"text":"I","radius":28.0,"thickness":1.1,"time":0.0,"color":0xff40ff40},"",cell,80.0),"ASCII I")
   info["i"]=gui.last_item_rect()
   gui.finish_layout_row()
   gui.text("Native transformed text")
   gui.layout_row([cell,cell],8.0)
   def list affine=gui.status_rect("affine","status","Affine text","",cell,76.0)
   pose(affine,font,false,0xff30dcff)
   info["affine"]=affine
   def list perspective=gui.status_rect("perspective","status","Perspective text","",cell,76.0)
   pose(perspective,font,true,0xff30dcff)
   info["perspective"]=perspective
   gui.finish_layout_row()
   gui.text("Motion / hard clipping")
   gui.layout_row([cell,cell],8.0)
   def dict o={"radius":24.0,"thickness":3.0,"motion":moving,"speed":2.8,"color":0xff40ff40,"bg":0x0040ff40}
   if fixed_time { o["time"]=0.71 }
   assert(spinner.draw("motion","SpinnerAng",o,"",cell,84.0),"motion spinner")
   info["motion"]=gui.last_item_rect()
   def list clip=gui.status_rect("clip","status","Clip test","",cell,84.0)
   def dict c=sp.context(30.0,0.0)
   c["scale"]=1.0
   sp.clip(c,[-12.0,-12.0,24.0,24.0])
   sp.dot(c,0.0,0.0,35.0,0xffe020e0)
   sp.clip(c,[100.0,100.0,1.0,1.0])
   sp.rect(c,-200.0,-200.0,200.0,200.0,0xff00ff00)
   sp.unclip(c)
   sp.unclip(c)
   sp.rect(c,-23.0,20.0,-13.0,30.0,0xff40ff40)
   assert(painter.paint(c,clip,font),"nested clip / SDF / restored clip")
   info["clip"]=clip
   gui.finish_layout_row()
   if popup {
      def f64 px=float(w)-min(230.0,float(w)*0.7),py=float(h)-150.0
      if !gui.popup_open("pose-popup") { assert(gui.open_popup("pose-popup",px,py),"open overlay") }
      if gui.begin_popup("pose-popup",min(208.0,float(w)-12.0)) {
         def list r=gui.status_rect("overlay-pose","status","Overlay text","",180.0,88.0)
         if r.len==4 {
            def dict p=sp.context(30.0,0.0)
            p["scale"]=1.0
            sp.dot(p,-65.0,0.0,8.0,0xffe020e0)
            sp.text(p,13.0,0.0,"OVERLAY",18.0,0xff30dcff,-0.23,1.0,1.0)
            assert(painter.paint(p,r,font),"popup painter")
            info["overlay"]=r
         }
         gui.end_popup()
      }
      ;; This later window paint must remain beneath the queued popup.
      gui.paint_rect(px,py,200.0,110.0,0xff242424)
   } else { gui.close_all_popups() }
   info["busy"]=gui.animation_busy()
   finish(out,w,h,packet)
}

@noinline
@effects(all)
fn run() {
   def int w=common.env_int_clamped("NY_SPINNER_WIDTH",1000,320,1600)
   def int h=common.env_int_clamped("NY_SPINNER_HEIGHT",900,600,1200)
   def bool reduced=common.env_truthy("NY_UI_REDUCED_MOTION")
   assert(gfx.set_backend_type(gfx.BACKEND_VK) && gfx.init_window(w,h,"Native Vulkan spinner proof",0,false,false,1),"Vulkan init")
   assert(gfx.get_active_backend()==gfx.BACKEND_VK,"real Vulkan only")
   def list fb=gfx.framebuffer_size_f64(float(w),float(h))
   assert(int(fb[0])==w && int(fb[1])==h,"native framebuffer size")
   gui.reset_state() gui.set_enabled(true) gui.set_headless_input(true) gui.set_dense(true)
   assert(gui.set_theme("Graphite Studio"))
   gui.set_scale(1.0)
   def int font=gfx.font_load_first(assets.UI_FONT_CANDIDATES,14)
   def int small=gfx.font_load_first(assets.UI_FONT_CANDIDATES,12)
   assert(font>0 && small>0,"actual fonts")
   gui.set_fonts(font,font,small)
   glyph_check(font)
   def list featured=spinner.featured()
   assert(featured.len==20,"20 featured designs")
   def dict state={"motion":false,"time":0.71}
   def dict info={}
   def ptr immediate=malloc(w*h*4),retained=malloc(w*h*4)
   assert(immediate && retained,"capture buffers")
   defer { free(immediate) free(retained) }
   gallery_frame(w,h,font,state,immediate,false)
   gallery_frame(w,h,font,state,immediate,false)
   save(immediate,w,h,"featured-"+to_str(w))
   proof_frame(w,h,font,info,immediate,false,false,true,true)
   proof_frame(w,h,font,info,immediate,false,false,true,true)
   save(immediate,w,h,"proof-immediate-"+to_str(w))
   def list a_rect=info["a"],i_rect=info["i"],affine_rect=info["affine"],perspective_rect=info["perspective"]
   def int a_ink=region_ink(immediate,w,h,a_rect,0),i_ink=region_ink(immediate,w,h,i_rect,0)
   def int affine_ink=region_ink(immediate,w,h,affine_rect,1),perspective_ink=region_ink(immediate,w,h,perspective_rect,1)
   print(["INK",a_rect,a_ink,i_rect,i_ink,affine_rect,affine_ink,perspective_rect,perspective_ink])
   assert(info.contains("overlay"),"measured overlay")
   mut bool valid=a_ink>20 && i_ink>10 && affine_ink>20 && perspective_ink>20
   def list overlay_rect=info["overlay"]
   def int overlay_text=region_ink(immediate,w,h,overlay_rect,1),overlay_dot=region_ink(immediate,w,h,overlay_rect,2)
   print(["OVERLAY-INK",overlay_rect,overlay_text,overlay_dot])
   valid=valid && overlay_text>20 && overlay_dot>20
   def list r=info["clip"]
   def int cx=int(float(r[0])+float(r[2])*0.5),cy=int(float(r[1])+float(r[3])*0.5)
   assert(pixel(immediate,w,cx,cy)==0xe020e0,"clip center SDF")
   assert(pixel(immediate,w,cx+20,cy)!=0xe020e0,"hard nested clip edge")
   assert(pixel(immediate,w,cx-18,cy+25)==0x40ff40,"clip restored after nested empty clip")
   proof_frame(w,h,font,info,retained,true,false,true,true)
   save(retained,w,h,"proof-packet-"+to_str(w))
   for key in ["a","i","affine","perspective","clip","overlay"] {
      def list bounds=info[key]
      def int delta=difference(immediate,retained,w,h,bounds)
      print("PACKET "+key+" changed="+to_str(delta))
      valid=valid && delta==0
   }
   proof_frame(w,h,font,info,immediate,false,true,false,false)
   proof_frame(w,h,font,info,immediate,false,true,false,false)
   def bool busy=bool(info["busy"])
   proof_frame(w,h,font,info,retained,false,true,false,false)
   def list motion_rect=info["motion"]
   def int delta=difference(immediate,retained,w,h,motion_rect)
   save(immediate,w,h,"motion-a-"+to_str(w))
   save(retained,w,h,"motion-b-"+to_str(w))
   print("MOTION reduced="+to_str(reduced)+" changed="+to_str(delta)+" busy="+to_str(busy))
   valid=valid && (reduced ? delta==0 && !busy : delta>5 && busy)
   proof_frame(w,h,font,info,immediate,false,false,false,false)
   proof_frame(w,h,font,info,retained,false,false,false,false)
   def int frozen_delta=difference(immediate,retained,w,h,motion_rect)
   print(["FROZEN",frozen_delta,info["busy"]])
   valid=valid && frozen_delta==0 && !bool(info["busy"])
   proof_frame(w,h,font,info,immediate,false,true,true,false)
   proof_frame(w,h,font,info,retained,false,true,true,false)
   def int fixed_delta=difference(immediate,retained,w,h,motion_rect)
   print(["EXPLICIT",fixed_delta,info["busy"]])
   valid=valid && fixed_delta==0 && !bool(info["busy"])
   batch.shutdown()
   gfx.shutdown()
   assert(valid,"glyph, overlay, packet and motion framebuffer checks")
   print("SPINNER-VULKAN-PROOF-OK "+to_str(w)+"x"+to_str(h))
}

run()
