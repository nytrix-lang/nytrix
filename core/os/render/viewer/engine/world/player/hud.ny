;; The interface of play: weapon, health, breath, aim and prompts. It uses the
;; editor palette and font size, so play and editor read as one app.
module core.os.render.viewer.engine.world.player.hud(draw,card,prompt,legend,wheel_pick,inspect_pick,inspect_step)
use core.os.render.viewer.engine.world.exhibits.suite as suite
use core
use core.os.render.viewer.graphics.voxel.stamps as stamps
use core.os.render.viewer.engine.world.weapons.attachments as attach
use core.os.render.viewer.engine.world.player.pad as pad
use core.os.render.viewer.engine.world.exhibits.plan as plan
use core.os.render.viewer.engine.ui.bindings as bindings
use core.os.render.window.consts as key
use core.os.render.viewer.interface.toolkit.gizmo as gizmo
use core.os.render.viewer.engine.world.player.practice as tuning
use core.os.render as gfx
use core.os.render.viewer.engine.ui.reticle as sight
use core.os.render.viewer.interface.toolkit.gui as gui
use core.os.render.viewer.interface.toolkit.icons as glyphs
use core.os.render.viewer.engine.world.player.vitals as vitals
use core.math.physics.bvh (low,high)
use core.os.fs as fs
use core.os.path as path
use core.common as common
use core.os.time (ticks)
use core.os.render.viewer.engine.world.exhibits.sandbox (punt_share)
use core.os.render.viewer.engine.world.range.drill as drill
use core.os.render.viewer.engine.world.player.pickups as pickups
use core.os.render.viewer.engine.world.range.capture as capture
use core.os.render.viewer.engine.world.player.progress as progress
use core.os.render.viewer.engine.world.weapons.icons as icons
use core.os.render.viewer.engine.world.range.training as training
use core.os.render.viewer.engine.world.weapons.muzzle as muzzle
use core.os.render.viewer.engine.world.parts.blocks as blocks
use core.os.render.viewer.graphics.voxel.terrain as terrain
use core.os.render.viewer.engine.world.ground.island as island

mut int _slot_seen= -2
mut f64 _names=0.0
mut f64 _full=0.0
mut dict _icons={}
def dict _empty_d={}
mut int _show_fps_env= -1

;; Weapon icons are side views made from each weapon's own model by
;; `icons.png_file` on first use and cached: white bodies with crease lines
;; and a dark rim, so a tint colours them. 0 for names with no model
;; (attachments, hands).
fn _icon(str name) int {
   if _icons.contains(name) { return int(_icons[name]) }
   def file=icons.png_file(name)
   mut int tex=0
   if file.len>0 && fs.is_file(file) {
      def int id=gfx.texture_load_ex(file,37,true,false,1,33071,33071,true,"")
      if id>0 { tex=id }
   }
   _icons[name]=tex
   tex
}

;; Draw an icon to fit a box of height h at x,y; returns its drawn width.
fn _draw_icon(str name,f64 x,f64 y,f64 h,any tone) f64 {
   def int tex=_icon(name)
   if tex<=0 { return 0.0 }
   def f64 scale=h/72.0
   _=gfx.draw_texture(tex,_px(x),_px(y),scale,tone)
   192.0*scale
}

fn _cube_icon(f64 x,f64 y,f64 h,list tone) {
   def f64 r=float(tone[0]),g=float(tone[1]),b=float(tone[2]),a=float(tone.get(3,1.0))
   ;; Pixel-art isometric cube in the 2D batch. Each pair of columns
   ;; shares its top and foot, including at fractional UI scale.
   def int lid=gfx.color_pack(r,g,b,a)
   def int left=gfx.color_pack(r*0.58,g*0.58,b*0.58,a)
   def int right=gfx.color_pack(r*0.80,g*0.80,b*0.80,a)
   def f64 cx=_px(x+h*0.5),base=_px(y),side=_px(h*0.5)
   for i in range(8) {
      def f64 lo=_px(float(i)*side/8.0),hi=_px(float(i+1)*side/8.0)
      def f64 top=base+_px((lo+hi)*0.25),join=base+side-(top-base)
      gfx.draw_rect_fast(cx-hi,top,hi-lo,join-top,lid)
      gfx.draw_rect_fast(cx+lo,top,hi-lo,join-top,lid)
      gfx.draw_rect_fast(cx-hi,join,hi-lo,side,left)
      gfx.draw_rect_fast(cx+lo,join,hi-lo,side,right)
   }
}

;; Whole pixels keep thin edges sharp instead of smeared across two.
fn _px(f64 v) f64 { float(int(v+0.5)) }

;; Cards have their corners cut at 45 degrees, not rounded: the same cut as
;; the loading panel. radius is the size of the cut.
fn _card(f64 x0,f64 y0,f64 w0,f64 h0,f64 radius,bool active) {
   def f64 x=_px(x0),y=_px(y0),w=_px(w0),h=_px(h0),c=_px(radius*0.75)
   gfx.draw_rect_sharp(x,y,w,h,gui.theme_color_alpha(active ? "surface_active" : "popup",active ? 0.95 : 0.80),c)
   _cut_line(x,y,w,h,c,active ? gui.accent() : gui.theme_color_alpha("border",0.8))
}

fn card(f64 x,f64 y,f64 w,f64 h,f64 radius) {
   "A panel in the interface's own style, for a scene's extra HUD."
   _card(x,y,w,h,radius,false)
}

fn _cut_line(f64 x,f64 y,f64 w,f64 h,f64 c,any tone) {
   def f64 a=x+0.5,b=y+0.5,r=x+w-0.5,d=y+h-0.5
   gfx.draw_line_2d(a+c,b,r-c,b,tone,1.0) gfx.draw_line_2d(r-c,b,r,b+c,tone,1.0)
   gfx.draw_line_2d(r,b+c,r,d-c,tone,1.0) gfx.draw_line_2d(r,d-c,r-c,d,tone,1.0)
   gfx.draw_line_2d(r-c,d,a+c,d,tone,1.0) gfx.draw_line_2d(a+c,d,a,d-c,tone,1.0)
   gfx.draw_line_2d(a,d-c,a,b+c,tone,1.0) gfx.draw_line_2d(a,b+c,a+c,b,tone,1.0)
}

;; Use the physical button label after remapping. Keep keyboard X and
;; the south face button distinct, even with a controller plugged in.
fn _symbol(str label) str {
   if label=="LMB" { return "pad-left-click" }
   if label=="RMB" { return "pad-right-click" }
   if label=="MMB" { return "pad-middle" }
   if !pad.hints() { return "" }
   if label=="Up" { return "pad-up" }
   if !pad.playstation() { return "" }
   if label=="Y" { return "pad-triangle" }
   if label=="X" { return "pad-square" }
   if label=="A" { return "pad-cross" }
   if label=="B" { return "pad-circle" }
   ""
}

fn _glyph(str name,f64 x,f64 y,f64 side,any tint) bool {
   if name=="" { return false }
   ;; Rasterised at the size it is drawn, one texel to a pixel: a large
   ;; picture squeezed to 14 pixels turns thin shapes to grey mush.
   def f64 edge=high(1.0,_px(side))
   def sprite=glyphs.icon_sprite(name,int(edge))
   if !is_dict(sprite) || int(sprite.get("tex",-1))<=0 { return false }
   def uv=sprite["uv"],w=float(sprite.get("width",edge)),h=float(sprite.get("height",edge))
   gfx.draw_sprite(int(sprite["tex"]),_px(x)+_px((edge-w)*0.5),_px(y)+_px((edge-h)*0.5),w,h,float(uv[0]),float(uv[1]),float(uv[2]),float(uv[3]),tint)
}

;; A button and what it does: mouse and pad buttons as pictures, keys as a
;; small cap with the letter. Returns where the next one starts.
fn _hint(any font,str button,str action,f64 x,f64 y,f64 u,any ink,any tone=0) f64 {
   def f64 side=gfx.font_line_height(int(font))
   def symbol=_symbol(button),mark=tone ? tone : gui.accent()
   mut f64 w=side
   if !_glyph(symbol,x,y,side,mark) {
      def f64 letters=float(gfx.measure_text_plain(int(font),button)),pad_x=_px(4.0*u)
      w=high(side,_px(letters)+pad_x*2.0)
      def f64 l=_px(x),t=_px(y),line=high(1.0,_px(u))
      gfx.draw_rect_sharp(l,t-line,w,_px(side)+line*2.0,gui.theme_color("surface_active"),_px(3.0*u))
      gfx.draw_text(font,button,l+_px((w-letters)*0.5),t,mark)
   }
   gfx.draw_text(font,action,_px(x+w+5.0*u),_px(y),ink)
   x+w+5.0*u+float(gfx.measure_text_plain(int(font),action))+14.0*u
}

fn _pad_name(str name) str {
   if !pad.playstation() { return name }
   if name=="LB" { return "L1" }
   if name=="RB" { return "R1" }
   if name=="Back" { return "Create" }
   name
}

;; Inline legends advance by the measured text width. Menus use fixed face
;; buttons, while play legends go through the player's physical bindings.
fn legend(any font,int button,str action,f64 x,f64 y,f64 u,bool mapped=true) f64 {
   def str key_name=_pad_name(bindings.pad_label(mapped ? bindings.pad_physical(button) : button))
   def f64 side=gfx.font_line_height(int(font))
   mut f64 width=side
   if !_glyph(_symbol(key_name),x,y,side,gui.accent()) {
      gfx.draw_text(font,key_name,x,y,gui.accent())
      width=float(gfx.measure_text_plain(int(font),key_name))
   }
   gfx.draw_text(font,action,x+width+4.0*u,y,gui.theme_color("text"))
   x+width+float(gfx.measure_text_plain(int(font),action))+16.0*u
}

;; A key cap and what it does, centred on x.
fn prompt(any font,str key,str action,f64 x,f64 y,f64 u) {
   def f64 text=gfx.font_line_height(int(font)),h=text+14.0*u
   def f64 aw=float(gfx.measure_text_plain(int(font),action))
   if key=="" {
      _card(x-aw*0.5-12.0*u,y,aw+24.0*u,h,8.0*u,false)
      gfx.draw_text(font,action,x-aw*0.5,y+7.0*u,gui.theme_color("text"))
      return
   }
   def str symbol=_symbol(key)
   def f64 kw=symbol!="" ? text+10.0*u : float(gfx.measure_text_plain(int(font),key))+14.0*u
   def f64 w=kw+aw+30.0*u,left=x-w*0.5
   _card(left,y,w,h,8.0*u,false)
   gfx.draw_rect_sharp(_px(left+8.0*u),_px(y+4.0*u),_px(kw),_px(h-8.0*u),gui.theme_color("surface_active"),_px(3.0*u))
   if !_glyph(symbol,left+13.0*u,y+7.0*u,text,gui.accent()) {
      gfx.draw_text(font,key,left+15.0*u,y+7.0*u,gui.accent())
   }
   gfx.draw_text(font,action,left+kw+18.0*u,y+7.0*u,gui.theme_color("text"))
}

mut list _notch_rim=[0.0,0.0,0.0,0.35]

fn _notch(f64 x,f64 y,f64 w0,f64 h0,f64 alpha) {
   ;; Square ticks on whole pixels, with a one pixel shadow rim.
   if !is_list(_notch_rim) || _notch_rim.len<4 { _notch_rim=[0.0,0.0,0.0,0.35] }
   _notch_rim[3]=0.35*alpha
   def f64 w=high(1.0,_px(w0)),h=high(1.0,_px(h0)),l=_px(x-w*0.5),t=_px(y-h*0.5)
   ;; A rim keeps the sight visible over middle grey. Leave the
   ;; interior untouched for the destination-colour blend.
   gfx.draw_rect(l-1.0,t-1.0,w+2.0,1.0,_notch_rim)
   gfx.draw_rect(l-1.0,t+h,w+2.0,1.0,_notch_rim)
   gfx.draw_rect(l-1.0,t,1.0,h,_notch_rim)
   gfx.draw_rect(l+w,t,1.0,h,_notch_rim)
   sight.tick(l,t,w,h,alpha)
}

;; Four ticks that open with speed and recoil and vanish behind the sights,
;; plus a cross for a quarter second after a target is struck.
fn _reticle(dict d,dict b,f64 cx,f64 cy,f64 u) {
   def f64 scale=u*tuning.reticle_scale
   def f64 calm=1.0-float(b["aim"])
   def int style=tuning.reticle_mode
   if calm>0.02 && style!=2 {
      def f64 kick=float(d.get("travel",0.0))
      def f64 gap=style==1 ? 7.0*scale : (8.0+6.0*float(b["stride"])+10.0*(kick>0.0 ? kick : 0.0)+(b["ground"] ? 0.0 : 7.0))*scale
      def f64 l=6.0*scale
      sight.begin()
      _notch(cx-gap-l*0.5,cy,l,1.6*scale,calm) _notch(cx+gap+l*0.5,cy,l,1.6*scale,calm)
      if style!=3 { _notch(cx,cy-gap-l*0.5,1.6*scale,l,calm) }
      _notch(cx,cy+gap+l*0.5,1.6*scale,l,calm)
      _=sight.flush()
   }
   def f64 wind=float(d.get("wind",0.0))
   if float(d.get("reload",0.0))>0.0 {
      ;; Keep the reload cue close to the sight without obscuring it.
      _bar(cx-24.0*u,cy+32.0*scale,48.0*u,3.0*u,float(d["cycle"]),gui.accent())
   } elif wind>0.02 {
      ;; Throw strength, under the aim point.
      def f64 span=64.0*u
      _bar(cx-span*0.5,cy+30.0*u,span,4.0*u,1.0,[0.0,0.0,0.0,0.45])
      _bar(cx-span*0.5,cy+30.0*u,span,4.0*u,wind,gui.accent())
   }
   def int score=int(d.get("score",0))
   if score>int(d.get("marked",0)) {
      d["marker"]=0.25
      d["critical_mark"]=float(d.get("headshot",0.0))>0.0
   }
   d["marked"]=score
   def f64 left=float(d.get("marker",0.0))
   if left<=0.0 { return }
   d["marker"]=left-gfx.get_frame_time()
   if tuning.marker_mode==0 { return }
   def f64 t=left/0.25
   def f64 near=(5.0+5.0*(1.0-t))*scale
   def f64 far=near+8.0*scale
   ;; Redundant shape and colour cues stay readable on bright scenes.
   def bool head=d.get("critical_mark",false)
   def color=head && tuning.marker_mode==1 ? [1.0,0.29,0.19,t] : [1.0,1.0,1.0,t]
   def rim=[0.02,0.025,0.04,0.72*t]
   if head {
      sight.begin()
      _notch(cx-4.0*scale,cy-far-2.0*scale,5.0*scale,2.0*scale,t)
      _notch(cx+4.0*scale,cy-far-2.0*scale,5.0*scale,2.0*scale,t)
      _=sight.flush()
   }
   for sx in [-1.0,1.0] {
      for sy in [-1.0,1.0] {
         def f64 x0=cx+near*float(sx),y0=cy+near*float(sy),x1=cx+far*float(sx),y1=cy+far*float(sy)
         gfx.draw_line_2d(x0,y0,x1,y1,rim,4.0*scale)
         gfx.draw_line_2d(x0,y0,x1,y1,color,2.0*scale)
      }
   }
}

fn _bar(f64 x0,f64 y0,f64 w0,f64 h0,f64 fill,any tone) {
   def f64 x=_px(x0),y=_px(y0),w=_px(w0),h=high(1.0,_px(h0))
   gfx.draw_rect(x,y,w,h,_ink(0.0,0.0,0.0,0.42))
   if fill>0.02 { gfx.draw_rect(x,y,_px(w*fill),h,tone) }
}

;; The held index doubles as the visible hand proxy during a pickup.
;; Inventory and aim indicators follow ownership, which begins after lifting.
fn _display_slot(dict d) int {
   d.contains("pickup_pending") ? -1 : int(d.get("held",-1))
}

;; Name, rounds and one tick per round, in the lower right corner.
fn _cut_guide(list lines,list vp,f64 w,f64 h,f64 scale) {
   ;; World lines are depth-tested. A fine second contour shows the
   ;; excavation below the surface without filling over the terrain.
   if vp.len<18 || lines.len==0 { return }
   def int coral=gfx.color_pack(1.0,0.31,0.16,0.66)
   def int shade=gfx.color_pack(0.13,0.03,0.02,0.38)
   for line in lines {
      def p=line[0],q=line[1]
      def a=gizmo.project_point(vp,w,h,p[0],p[1],p[2])
      def b=gizmo.project_point(vp,w,h,q[0],q[1],q[2])
      if !is_list(a) || !is_list(b) { continue }
      _=gfx.draw_line_fast(a[0],a[1],b[0],b[1],2.7*scale,shade)
      _=gfx.draw_line_fast(a[0],a[1],b[0],b[1],1.3*scale,coral)
   }
}

fn _mine_card(dict d,any font,f64 right,f64 bottom,f64 u) {
   def f64 w=284.0*u,h=106.0*u,x=right-w,y=bottom-h,text=gfx.font_line_height(int(font))
   _card(x,y,w,h,10.0*u,false)
   if d.get("mine_aim",{}).get("sculpt",false) {
      def bool pad_on=pad.hints()
      def str brush=to_str(d.get("sculpt_mode","Sculpt"))
      def bool signed=brush=="Sculpt" || brush=="Cliff" || brush=="River"
      gfx.draw_text(font,brush+"   "+to_str(d.get("brush_radius",4.0))+" m",x+14.0*u,y+10.0*u,gui.accent())
      def f64 raise=_hint(font,pad_on ? (pad.playstation() ? "R2" : "RT") : "LMB",signed ? "Lower" : "Apply",x+14.0*u,y+12.0*u+text,u,gui.theme_color("text"))
      _=_hint(font,pad_on ? (pad.playstation() ? "L2" : "LT") : "RMB",signed ? "Raise" : "Apply",raise,y+12.0*u+text,u,gui.theme_color("text"))
      if pad_on {
         def f64 next=legend(font,pad.UP,"Size",x+14.0*u,y+14.0*u+text*2.0,u)
         _=legend(font,pad.Y,"Restore",next,y+14.0*u+text*2.0,u)
      } else {
         def f64 next=_hint(font,bindings.play_hint(key.KEY_T,pad.UP,false),"Size",x+14.0*u,y+15.0*u+text*2.0,u,gui.theme_color("text_dim"))
         _=_hint(font,bindings.play_hint(key.KEY_R,pad.Y,false),"Restore",next,y+15.0*u+text*2.0,u,gui.theme_color("text_dim"))
      }
      return
   }
   def list tone=d.get("mine_color",[0.58,0.76,0.82,1.0])
   _cube_icon(x-50.0*u,y+(h-40.0*u)*0.5,40.0*u,tone)
   def bool controller=pad.hints()
   if d.get("mine_aim",{}).get("world",false) {
      def str tool=d.get("brush","Block")
      def str size=stamps.sized(tool) ? " "+to_str(2*int(d.get("brush_radius",2))+1) : ""
      def str op=tool=="Blueprint" ? "Paste" : tool=="Paint" || tool=="Ignite" ? tool : "Place"
      def str left=controller ? (pad.playstation() ? "R2" : "RT") : "LMB"
      def str other=controller ? (pad.playstation() ? "L2" : "LT") : "RMB"
      def f64 tx=x+14.0*u
      gfx.draw_text(font,tool+size+"  /  "+to_str(d.get("mine_name","Block")),tx,y+10.0*u,gui.theme_color("text"))
      def list cut=[1.0,0.51,0.38,1.0],add=op=="Place" ? [0.30,1.0,0.80,1.0] : [1.0,0.78,0.32,1.0]
      _=_hint(font,left,(tool=="Blueprint" ? "Copy " : "Cut ")+to_str(d.get("cut_count",0)),tx,y+12.0*u+text,u,cut,cut)
      _=_hint(font,other,op+" "+to_str(d.get("add_count",0)),tx+122.0*u,y+12.0*u+text,u,add,add)
      _=_hint(font,bindings.play_hint(key.KEY_T,pad.UP,controller),"Palette",tx,y+15.0*u+text*2.0,u,gui.theme_color("text_dim"))
      if stamps.sized(tool) { _=_hint(font,bindings.play_hint(key.KEY_R,pad.Y,controller),"Size",tx+122.0*u,y+15.0*u+text*2.0,u,gui.theme_color("text_dim")) }
      def str hint=d.get("mine_aim",{}).get("can_break",false) ? (controller ? "Hold to repeat" : "MMB  Pick block") : to_str(d.get("mine_aim",{}).get("hint",""))
      if hint=="MMB  Pick block" { _=_hint(font,"MMB","Pick block",tx,y+18.0*u+text*3.0,u,gui.theme_color("text")) }
      else { gfx.draw_text(font,hint,tx,y+18.0*u+text*3.0,gui.theme_color("text")) }
      return
   }
   gfx.draw_text(font,"Build / "+to_str(d.get("mine_name","Block")),x+14.0*u,y+10.0*u,gui.theme_color("text"))
   def f64 place=_hint(font,controller ? (pad.playstation() ? "R2" : "RT") : "LMB","Break",x+14.0*u,y+12.0*u+text,u,gui.theme_color("text_dim"))
   _=_hint(font,controller ? (pad.playstation() ? "L2" : "LT") : "RMB","Place",place,y+12.0*u+text,u,gui.theme_color("text_dim"))
   if controller { _=legend(font,pad.UP,"Blocks",x+14.0*u,y+14.0*u+text*2.0,u) }
   else { _=_hint(font,bindings.play_hint(key.KEY_T,pad.UP,false),"Creative palette",x+14.0*u,y+15.0*u+text*2.0,u,gui.theme_color("text_dim")) }
   def dict aim=d.get("mine_aim",{})
   def str target=to_str(aim.get("name",""))
   def str reset=bool(aim.get("can_reset",false)) ? bindings.play_hint(key.KEY_R,pad.Y,controller)+" Reset "+target : "Aim at a miniature"
   def f64 last=y+18.0*u+text*3.0
   if !controller && aim.get("can_break",false) {
      def f64 next=_hint(font,"MMB","Pick block",x+14.0*u,last,u,gui.theme_color("text"))
      if aim.get("can_reset",false) { _=_hint(font,bindings.play_hint(key.KEY_R,pad.Y,false),"Reset",next,last,u,gui.theme_color("text")) }
   } elif controller && aim.get("can_reset",false) { _=legend(font,pad.Y,"Reset "+target,x+14.0*u,last,u) }
   elif !bool(aim.get("world",false)) { gfx.draw_text(font,reset,x+14.0*u,last,gui.theme_color_alpha("text",0.66)) }
}

fn _weapon(dict d,any font,any big,f64 right,f64 bottom,f64 u) {
   def int held=int(d["held"])
   def item=d["tools"][held]
   def str primary=pad.hints() ? (pad.playstation() ? "R2" : "RT") : "LMB"
   def str secondary=pad.hints() ? (pad.playstation() ? "L2" : "LT") : "RMB"
   def int rounds=int(item["rounds"]),size=int(item["capacity"])
   def bool reload=float(d["reload"])>0.0,low_ammo=rounds*4<=size
   def f64 w=196.0*u,h=76.0*u,x=right-w,y=bottom-h,text=gfx.font_line_height(int(font)),tall=gfx.font_line_height(int(big))
   _card(x,y,w,h,10.0*u,false)
   def f64 ih=40.0*u
   _=_draw_icon(to_str(item["name"]),x-ih*192.0/72.0-10.0*u,y+(h-ih)*0.5,ih,[1.0,1.0,1.0,0.92])
   if d.contains("pickup_pending") {
      gfx.draw_text(font,"Picking up",x+14.0*u,y+12.0*u,gui.theme_color("text_dim"))
      gfx.draw_text(font,item["name"],x+14.0*u,y+14.0*u+text,gui.theme_color("text"))
      _bar(x+14.0*u,y+h-14.0*u,w-28.0*u,4.0*u,
         low(1.0,high(0.0,float(d.get("lift_t",0.0)))),gui.accent())
      return
   }
   gfx.draw_text(font,item["name"],x+14.0*u,y+12.0*u,gui.theme_color("text"))
   def int drive=int(d.get("mode",held))
   ;; Slot 4 is the katana (muzzle.KATANA_SLOT).
   if held==4 {
      _=_hint(font,primary,"Cut, or hold",x+14.0*u,y+14.0*u+text,u,gui.theme_color("text_dim"))
      _bar(x+14.0*u,y+h-14.0*u,w-28.0*u,3.0*u,1.0-float(d.get("katana",0.0))/high(0.01,float(d.get("katana_len",0.62))),item["color"])
      return
   }
   if drive==13 {
      ;; Launcher: four rockets, one back every 3 s.
      def int have=int(d.get("rockets",4))
      if have>0 { _=_hint(font,primary,"Fire rocket",x+14.0*u,y+14.0*u+text,u,gui.theme_color("text_dim")) }
      else { gfx.draw_text(font,"Reloading rocket",x+14.0*u,y+14.0*u+text,gui.theme_color("text_dim")) }
      def f64 span=w-28.0*u,gap=4.0*u,each=(span-gap*3.0)/4.0
      for i in range(4) {
         gfx.draw_rect(_px(x+14.0*u+float(i)*(each+gap)),_px(y+h-14.0*u),_px(each),high(1.0,_px(4.0*u)),i<have ? _ink(0.62,0.70,0.36,1.0) : _ink(0.0,0.0,0.0,0.42))
      }
      return
   }
   if drive>=10 {
      def f64 hx=x+14.0*u,hy=y+14.0*u+text
      def dim=gui.theme_color("text_dim")
      if drive==10 && int(d.get("carry",0))>0 { gfx.draw_text(font,"R rotate   Scroll range",hx,hy,dim) }
      elif drive==10 { _=_hint(font,primary,"Push",_hint(font,secondary,"Lift",hx,hy,u,dim),hy,u,dim) }
      elif drive==11 { _=_hint(font,secondary,"Amber",_hint(font,primary,"Blue",hx,hy,u,dim),hy,u,dim) }
      else { _=_hint(font,primary,"Hold to pull",hx,hy,u,dim) }
      _bar(x+14.0*u,y+h-14.0*u,w-28.0*u,3.0*u,1.0,item["color"])
      return
   }
   mut str status=d.get("ap",false) && held!=2 ? "Ready  AP" : "Ready"
   if reload { status="Reloading" }
   elif low_ammo {
      status=(rounds==0 ? "Empty" : "Low")+"  "+(pad.hints() ? bindings.pad_label(bindings.pad_physical(pad.Y),pad.playstation()) : bindings.play_hint(key.KEY_R,pad.Y,false))+" reload"
      if float(gfx.measure_text_fast(font,status)[0])>w-28.0*u { status=rounds==0 ? "Empty" : "Low ammo" }
   }
   gfx.draw_text(font,status,x+14.0*u,y+14.0*u+text,
      low_ammo && !reload ? gui.theme_color("warn") : gui.theme_color("text_dim"))
   def str count=to_str(rounds),rest="/"+to_str(size)
   def f64 rw=float(gfx.measure_text_fast(font,rest)[0]),cw=float(gfx.measure_text_fast(big,count)[0])
   gfx.draw_text(font,rest,right-14.0*u-rw,y+12.0*u+tall-text,gui.theme_color("text_dim"))
   gfx.draw_text(big,count,right-18.0*u-rw-cw,y+11.0*u,low_ammo ? gui.theme_color("warn") : gui.theme_color("text"))
   def f64 span=w-28.0*u,row=y+h-14.0*u
   if reload { _bar(x+14.0*u,row,span,4.0*u,float(d["cycle"]),gui.accent()) return }
   def f64 gap=2.0*u,each=(span-gap*float(size-1))/float(size)
   for i in range(size) {
      def f64 l=_px(x+14.0*u+float(i)*(each+gap)),r=_px(x+14.0*u+float(i)*(each+gap)+each)
      gfx.draw_rect(l,_px(row),high(1.0,r-l),high(1.0,_px(4.0*u)),
         i<rounds ? (low_ammo ? gui.theme_color("warn") : gui.accent()) : [0.0,0.0,0.0,0.42])
   }
}

;; Number keys above the weapon. Names show for a moment after a change.
fn _slots(dict d,any font,f64 right,f64 bottom,f64 u) {
   if pad.hints() {
      prompt(font,_pad_name(bindings.play_hint(key.KEY_TAB,pad.LB,true)),"Hold for gear",right-92.0*u,bottom-gfx.font_line_height(int(font))-14.0*u,u)
      return
   }
   def int held=_display_slot(d)
   if held!=_slot_seen { _slot_seen=held _names=1.8 }
   _names=_names>0.0 ? _names-gfx.get_frame_time() : 0.0
   def f64 text=gfx.font_line_height(int(font)),h=text+10.0*u
   mut f64 x=right
   for k in range(d["tools"].len+1) {
      def int slot=d["tools"].len-k
      def int index=slot-1
      def bool active=index==held,owned=index<0 || d["tools"][index]["owned"]
      def str key=to_str(slot),name=index<0 ? "Hands" : to_str(d["tools"][index]["name"])
      def bool wide=active && _names>0.0
      def f64 kw=float(gfx.measure_text_fast(font,key)[0]),w=kw+18.0*u+(wide ? float(gfx.measure_text_fast(font,name)[0])+8.0*u : 0.0)
      x-=w
      _card(x,bottom-h,w,h,7.0*u,active)
      gfx.draw_text(font,key,x+9.0*u,bottom-h+5.0*u,active ? gui.accent() : gui.theme_color_alpha("text",owned ? 0.75 : 0.25))
      if wide { gfx.draw_text(font,name,x+17.0*u+kw,bottom-h+5.0*u,gui.theme_color("text")) }
      x-=6.0*u
   }
}

;; Health and breath in the lower left corner. Both rest out of sight.
fn _vitals(dict state,any font,f64 left,f64 bottom,f64 u) {
   def v=vitals.of(state)
   def f64 health=float(v["health"]),air=float(v["air"]),shield=float(v.get("shield",1.0)),dt=gfx.get_frame_time()
   def f64 stamina=float(v.get("stamina",1.0))
   _full=health<0.999 || air<0.999 || shield<0.999 || stamina<0.999 ? 2.0 : (_full>0.0 ? _full-dt : 0.0)
   if _full<=0.0 && !tuning.always_health { return }
   def f64 text=gfx.font_line_height(int(font)),w=196.0*u
   def bool wet=air<0.999
   ;; Shield and health share the top row as one split bar; breath adds a
   ;; row under water.
   ;; Stamina sits under them as a slim row while it refills, so the aim
   ;; point stays clear.
   def bool tired=stamina<0.999
   def int rows=wet ? 2 : 1
   def f64 h=float(rows)*(text+16.0*u)+12.0*u+(tired ? text+12.0*u : 0.0)
   mut f64 y=bottom-h
   _card(left,y,w,h,10.0*u,false)
   y+=9.0*u
   for row in range(rows) {
      def f64 fill=row==0 ? health : air
      def str amount=row==0 ? to_str(int(health*100.0+0.5))+(shield>0.005 ? "  +"+to_str(int(shield*100.0+0.5)) : "") : to_str(int(fill*100.0+0.5))
      gfx.draw_text(font,row==0 ? "Health" : "Breath",left+14.0*u,y,gui.theme_color("text_dim"))
      gfx.draw_text(font,amount,left+w-14.0*u-float(gfx.measure_text_fast(font,amount)[0]),y,gui.theme_color("text"))
      if row==0 {
         ;; Health on the left two thirds, shield on the right third.
         def f64 span=w-28.0*u,gap=3.0*u,hw=(span-gap)*0.66
         _bar(left+14.0*u,y+text+3.0*u,hw,4.0*u,fill,fill<0.35 ? gui.theme_color("warn") : gui.accent())
         _bar(left+14.0*u+hw+gap,y+text+3.0*u,span-hw-gap,4.0*u,shield,[0.55,0.82,1.0,1.0])
      } else {
         _bar(left+14.0*u,y+text+3.0*u,w-28.0*u,4.0*u,fill,fill<0.35 ? gui.theme_color("warn") : [0.42,0.72,0.92,1.0])
      }
      y+=text+16.0*u
   }   if tired {
      def bool winded=v.get("winded",false)
      def tone=winded ? [1.0,0.62,0.22,1.0] : [0.86,0.90,0.96,1.0]
      gfx.draw_text(font,winded ? "Winded" : "Stamina",left+14.0*u,y-2.0*u,gui.theme_color("text_dim"))
      def str amount=to_str(int(stamina*100.0+0.5))
      gfx.draw_text(font,amount,left+w-14.0*u-float(gfx.measure_text_fast(font,amount)[0]),y-2.0*u,gui.theme_color("text"))
      _bar(left+14.0*u,y+text+1.0*u,w-28.0*u,3.0*u,stamina,tone)
   }
}

;; Stamina: a thin strip under the aim point while it is not full. It
;; turns amber when winded.
fn _stamina(dict state,f64 w,f64 h,f64 u) {
   def v=vitals.of(state)
   def f64 left=float(v.get("stamina",1.0))
   if left>=0.999 { return }
   def f64 span=_px(120.0*u),x=_px(w*0.5-span*0.5),y=_px(h*0.5+64.0*u)
   def f64 fade=left>0.9 ? (1.0-left)*10.0 : 1.0
   gfx.draw_rect(x-1.0,y-1.0,span+2.0,_px(3.0*u)+2.0,_ink(0.0,0.0,0.0,0.40*fade))
   def tone=v.get("winded",false) ? [1.0,0.62,0.22,0.95*fade] : [0.92,0.95,1.0,0.85*fade]
   if left>0.0 { gfx.draw_rect(x,y,_px(span*left),_px(3.0*u),tone) }
}

;; A red rim that fades as the body recovers. Below 35% health a darker
;; rim stays and beats like a pulse, faster as health drops.
fn _pain(dict state,f64 w,f64 h) {
   def v=vitals.of(state)
   def f64 health=float(v.get("health",1.0))
   mut f64 hurt=float(v["hurt"])
   if health<0.35 {
      def f64 low_share=(0.35-health)/0.35
      def f64 rate=1.1+0.9*low_share
      def f64 t=float(ticks()%100000000000)/1000000000.0
      def f64 beat=0.5+0.5*sin(6.2831853*rate*t)
      def f64 rim=low_share*(0.30+0.25*beat*beat)
      if rim>hurt { hurt=rim }
   }
   if hurt<=0.01 { return }
   def int steps=12
   def f64 deep=h*0.16/float(steps)
   for i in range(steps) {
      def f64 k=1.0-float(i)/float(steps),e=deep*float(i),a=0.42*hurt*k*k
      def tone=[0.55,0.03,0.02,a]
      gfx.draw_rect(e,e,w-2.0*e,deep,tone) gfx.draw_rect(e,h-e-deep,w-2.0*e,deep,tone)
      gfx.draw_rect(e,e+deep,deep,h-2.0*(e+deep),tone) gfx.draw_rect(w-e-deep,e+deep,deep,h-2.0*(e+deep),tone)
   }
}

;; Hold Tab: hands and every owned weapon sit around a ring. The mouse
;; points, the camera holds still, and letting go of Tab takes the one
;; pointed at.
fn _wheel_items(dict d) list {
   mut list items=[-1]
   def tools=d["tools"]
   for i in range(min(attach.SMG+1,tools.len)) { if tools[i]["owned"] { items=items.append(i) } }
   ;; Picking Wings toggles flight equipment without stowing the held tool.
   items.append(-3)
}

fn wheel_pick(dict state) int {
   "The slot the wheel points at: -2 for none, -1 for hands, -3 for wings, else a weapon."
   def wheel=state.get("wheel",{})
   if !state.contains("drill") || !wheel.get("open",false) { return -2 }
   def items=_wheel_items(state["drill"])
   def f64 x=float(wheel.get("x",0.0)),y=float(wheel.get("y",0.0))
   if x*x+y*y<9.0 || items.len==0 { return -2 }
   ;; Clockwise from straight up.
   mut f64 a=atan2(x,y)
   if a<0.0 { a+=6.28318530718 }
   def int n=items.len
   int(items[int(a/6.28318530718*float(n)+0.5)%n])
}

;; A filled ring wedge, from clockwise angle a0 to a1 in degrees.
fn _wedge(f64 cx,f64 cy,f64 r0,f64 r1,f64 a0,f64 a1,list tone) {
   _=gfx.draw_sector(cx,cy,r0,r1,a0,a1,tone,360)
}

fn _wheel(dict state,any font,f64 w,f64 h,f64 u) {
   def wheel=state.get("wheel",{})
   if !wheel.get("open",false) { return }
   def d=state["drill"],items=_wheel_items(state["drill"])
   def int pick=wheel_pick(state),held=_display_slot(d)
   def f64 open=min(1.0,float(wheel.get("t",1.0))*7.0)
   def f64 ease=open*open*(3.0-2.0*open)
   gfx.draw_rect_fast(0.0,0.0,w,h,gfx.color_pack(0.0,0.0,0.0,0.40*ease))
   ;; A segmented ring: one wedge per item with a hairline gap, the wedge
   ;; pointed at lifts out and fills with the weapon colour, an accent arc
   ;; rides its outer edge, and the hub names it with its ammunition.
   def f64 cx=w*0.5,cy=h*0.5
   def f64 outer=(172.0+10.0*ease)*u,inner=78.0*u,mid=(outer+inner)*0.5
   def int n=items.len
   def f64 span=360.0/float(n),gap=high(0.8,3.0*u/outer*57.29578)
   gfx.draw_ring(cx,cy,inner-6.0*u,outer+6.0*u,[0.01,0.01,0.03,0.42*ease])
   for k in range(n) {
      def int slot=int(items[k])
      def bool active=slot==pick,current=slot== -3 ? state.get("wings",false) : slot==held
      def list tone=slot>=0 ? d["tools"][slot]["color"] : [0.85,0.88,0.95,1.0]
      ;; Wedge k is centred straight up and runs clockwise; the sector
      ;; angle counts from +x with screen y down.
      def f64 c=float(k)*span-90.0
      def f64 lift=active ? 8.0*u : 0.0
      def f64 a0=c-span*0.5+gap*0.5,a1=c+span*0.5-gap*0.5
      def f64 ox=cos(c*0.01745329)*lift,oy=sin(c*0.01745329)*lift
      def list fill=active ? [0.06+float(tone[0])*0.40,0.06+float(tone[1])*0.40,0.08+float(tone[2])*0.40] :
      (current ? [0.11,0.12,0.17] : [0.065,0.07,0.10])
      _wedge(cx+ox,cy+oy,inner,outer,a0,a1,[float(fill[0]),float(fill[1]),float(fill[2]),1.0])
      if active {
         _wedge(cx+ox,cy+oy,outer-4.0*u,outer,a0,a1,[float(tone[0]),float(tone[1]),float(tone[2]),1.0])
         _wedge(cx+ox,cy+oy,inner,inner+2.0*u,a0,a1,[0.45,0.47,0.55,1.0])
      } elif current {
         _wedge(cx,cy,outer-2.5*u,outer,a0,a1,gui.accent())
      }
      def f64 r=mid+lift
      def f64 px=cx+cos(c*0.01745329)*r,py=cy+sin(c*0.01745329)*r
      def str name=slot== -3 ? "Wings" : (slot<0 ? "Hands" : to_str(d["tools"][slot]["name"]))
      def str key=slot== -3 ? (current ? "On" : "Off") : to_str(slot+1)
      def bool pic=slot>=0 && _icon(name)>0
      ;; The icon fits the wedge: its width is capped by the chord at mid radius.
      def f64 chord=2.0*mid*sin(span*0.5*0.01745329)*0.78
      def f64 aspect=192.0/72.0
      def f64 ih=min((active ? 30.0 : 24.0)*u,chord/aspect),iw=ih*aspect
      def f64 text=gfx.font_line_height(int(font))
      def f64 nw=float(gfx.measure_text_fast(font,name)[0])
      if pic {
         def list tint=active ? [1.0,1.0,1.0,ease] : [0.78,0.80,0.86,0.80*ease]
         _=_draw_icon(name,px-iw*0.5,py-ih*0.5-text*0.35,ih,tint)
         gfx.draw_text(font,name,px-nw*0.5,py+ih*0.5-text*0.2,gui.theme_color_alpha(active ? "text" : "text_dim",ease))
      } else {
         gfx.draw_text(font,name,px-nw*0.5,py-text*0.5,gui.theme_color_alpha(active ? "text" : "text_dim",ease))
      }
      ;; Slot key near the inner rim.
      def f64 kr=inner+11.0*u
      def f64 kx=cx+ox+cos(c*0.01745329)*kr,ky=cy+oy+sin(c*0.01745329)*kr
      def f64 kw=float(gfx.measure_text_fast(font,key)[0])
      gfx.draw_text(font,key,kx-kw*0.5,ky-text*0.5,active ? gui.accent() : gui.theme_color_alpha("text",0.40*ease))
   }
   ;; Hub.
   gfx.draw_circle(cx,cy,inner-12.0*u,[0.02,0.02,0.05,0.85*ease],96)
   if pick!= -2 {
      def f64 text=gfx.font_line_height(int(font))
      def str title=pick== -3 ? "Wings" : (pick<0 ? "Hands" : to_str(d["tools"][pick]["name"]))
      def str sub=pick== -3 ? (state.get("wings",false) ? "Stow" : "Equip") : (pick<0 ? "melee" :
         to_str(int(d["tools"][pick].get("rounds",0)))+" / "+to_str(int(d["tools"][pick].get("capacity",d["tools"][pick].get("rounds",0)))))
      def f64 tw=float(gfx.measure_text_fast(font,title)[0]),sw=float(gfx.measure_text_fast(font,sub)[0])
      gfx.draw_text(font,title,cx-tw*0.5,cy-text-2.0*u,gui.theme_color("text"))
      gfx.draw_text(font,sub,cx-sw*0.5,cy+2.0*u,gui.theme_color("text_dim"))
   }
   ;; The pointer: a notch on the hub rim toward the mouse.
   def f64 x=float(wheel.get("x",0.0)),y=float(wheel.get("y",0.0))
   def f64 len=sqrt(x*x+y*y)
   if len>3.0 {
      def f64 deg=atan2(-y,x)*57.29578
      _wedge(cx,cy,inner-12.0*u,inner-7.0*u,deg-14.0,deg+14.0,gui.accent())
   }
}

;; Inspect (T): the held gun's mounts in columns of cards, the stats on the
;; right. The mouse moves a cursor (the view holds still), a click fits the
;; card under it. Card rectangles of the last frame drive the pick.
mut list _inspect_rects=[]
mut list _inspect_size=[0.0,0.0]

fn inspect_pick(dict state) list {
   "[mount, name] under the inspect cursor, or []."
   def ins=state.get("inspect",{})
   if !ins.get("open",false) { return [] }
   def f64 x=float(_inspect_size[0])*0.5+float(ins.get("x",0.0)),y=float(_inspect_size[1])*0.5+float(ins.get("y",0.0))
   for r in _inspect_rects {
      if x>=float(r[0]) && x<=float(r[2]) && y>=float(r[1]) && y<=float(r[3]) { return [r[4],r[5]] }
   }
   []
}

fn _mount_labels(dict d,any font,list vp,f64 w,f64 h,f64 u,str hot) {
   ;; Each mount of the held gun gets a dot on the model, a leader up and
   ;; to the left, and its name; the mount of the card under the cursor
   ;; lights up in the accent colour. Points come from rangeview._fitted.
   def marks=d.get("mount_marks",[])
   if vp.len<18 || !is_list(marks) { return }
   def f64 text=gfx.font_line_height(int(font))
   mut int k=0
   for m in marks {
      def str name=to_str(m[0])
      def at=m[1]
      def xy=gizmo.project_point(vp,w,h,float(at[0]),float(at[1]),float(at[2]))
      if is_list(xy) && xy.len>=2 {
         def f64 px=float(xy[0]),py=float(xy[1])
         def bool on=name==hot
         def list ink=on ? gui.accent() : gui.theme_color_alpha("text",0.85)
         ;; Stagger the labels so neighbouring mounts do not overlap.
         def f64 lx=px-(36.0+14.0*float(k%2))*u,ly=py-(54.0+30.0*float(k))*u
         gfx.draw_line_2d(px,py,lx,ly+text*0.5,ink,1.0)
         gfx.draw_circle(px,py,(on ? 5.0 : 3.5)*u,ink,16)
         def f64 tw=float(gfx.measure_text_fast(font,name)[0])
         gfx.draw_rect(_px(lx-tw-10.0*u),_px(ly-2.0*u),_px(tw+8.0*u),_px(text+4.0*u),_ink(0.02,0.025,0.04,0.70))
         gfx.draw_text(font,name,lx-tw-6.0*u,ly,on ? gui.accent() : gui.theme_color("text"))
      }
      k+=1
   }
}

fn inspect_step(dict state,int sx,int sy) list {
   "Cursor offset [x,y] of the card next to the cursor toward (sx,sy) for d-pad navigation; off a card, the nearest card. [] when nothing qualifies."
   def ins=state.get("inspect",{})
   if !ins.get("open",false) || _inspect_rects.len==0 { return [] }
   def f64 hw=float(_inspect_size[0])*0.5,hh=float(_inspect_size[1])*0.5
   mut f64 x=hw+float(ins.get("x",0.0))
   mut f64 y=hh+float(ins.get("y",0.0))
   mut bool on=false
   ;; On a card, step from its centre: the stick may have left the cursor
   ;; near an edge, which would skew the cone.
   for r in _inspect_rects {
      if !on && x>=float(r[0]) && x<=float(r[2]) && y>=float(r[1]) && y<=float(r[3]) {
         on=true x=(float(r[0])+float(r[2]))*0.5 y=(float(r[1])+float(r[3]))*0.5
      }
   }
   mut f64 best=1.0e18
   mut list at=[]
   for r in _inspect_rects {
      def f64 cx=(float(r[0])+float(r[2]))*0.5,cy=(float(r[1])+float(r[3]))*0.5
      def f64 ex=cx-x,ey=cy-y
      mut f64 score=ex*ex+ey*ey
      mut bool ok=true
      if on {
         def f64 along=ex*float(sx)+ey*float(sy)
         def f64 side=sx!=0 ? ey : ex
         ;; Only cards within 45 degrees of the press: the end of a column
         ;; stays put instead of jumping sideways.
         ok=along>1.0 && abs(side)<=along
         score=along*along+side*side*4.0
      }
      if ok && score<best { best=score at=[cx-hw,cy-hh] }
   }
   at
}

fn _stat_bar(any font,f64 x,f64 y,f64 w,f64 u,str label,f64 now,f64 next,bool lower_better) {
   ;; 1.0 is the gun's own value at the middle of the bar.
   def f64 text=gfx.font_line_height(int(font))
   gfx.draw_text(font,label,x,y,gui.theme_color("text_dim"))
   def f64 by=y+text+3.0*u,bw=w,bh=4.0*u
   gfx.draw_rect(_px(x),_px(by),_px(bw),_px(bh),gui.theme_color_alpha("text",0.12))
   def f64 a=min(1.0,max(0.0,now*0.5)),b=min(1.0,max(0.0,next*0.5))
   gfx.draw_rect(_px(x),_px(by),_px(bw*min(a,b)),_px(bh),gui.theme_color_alpha("text",0.70))
   if abs(b-a)>0.001 {
      def bool good=lower_better ? b<a : b>a
      def list tone=good ? [0.35,0.90,0.50,1.0] : [1.0,0.40,0.32,1.0]
      gfx.draw_rect(_px(x+bw*min(a,b)),_px(by),_px(bw*abs(b-a)),_px(bh),tone)
   }
   gfx.draw_rect(_px(x+bw*0.5),_px(by-2.0*u),1.0,_px(bh+4.0*u),gui.theme_color_alpha("text",0.45))
}

fn _creative(dict state,any font,f64 w,f64 h) {
   def ins=state["inspect"],d=state["drill"]
   def bool world=ins.get("world",false)
   def list items=world ? terrain.materials() : blocks.materials()
   def list tools=stamps.tools
   def int rows=(items.len+(world ? 3 : 0)+4)/5
   def f64 tool_space=world ? 42.0+42.0*float((tools.len+4)/5) : 0.0
   def f64 t=gfx.font_line_height(int(font)),u=min(t/18.0,min(w/604.0,h/(128.0+tool_space+83.0*float(rows))))
   def f64 width=564.0*u,step=108.0*u,row=83.0*u
   def f64 height=(92.0+tool_space)*u+float(rows)*row
   def f64 x=(w-width)*0.5,y=(h-height)*0.5
   def f64 mx=w*0.5+float(ins["x"]),my=h*0.5+float(ins["y"])
   def list ink=[0.93,0.96,1.0,1.0],dim=[0.62,0.70,0.78,1.0],accent=[0.42,0.94,0.76,1.0]
   gfx.draw_rect(0.0,0.0,w,h,[0.012,0.025,0.048,0.52])
   gfx.draw_rect_rounded_sdf(x,y,width,height,18.0*u,[0.035,0.056,0.084,0.97])
   gfx.draw_text(font,world ? "Creative blocks" : "Model blocks",x+17.0*u,y+14.0*u,ink)
   if pad.hints() {
      def f64 next=legend(font,pad.A,"Choose",x+width-206.0*u,y+14.0*u,u,false)
      _=legend(font,pad.B,"Close",next,y+14.0*u,u,false)
   } else {
      def str hint="Click to choose    "+bindings.play_hint(key.KEY_T,pad.UP,false)+"  Close"
      gfx.draw_text(font,hint,x+width-17.0*u-float(gfx.measure_text_fast(font,hint)[0]),y+14.0*u,dim)
   }
   _inspect_size=[w,h]
   mut list rects=[]
   mut str caption=(pad.hints() ? (pad.playstation() ? "L2" : "LT") : "Right click")+(world ? " uses the selected tool" : " places the selected block")
   for i in range(items.len+(world ? tools.len : 0)) {
      def bool brush=i>=items.len
      def int k=brush ? i-items.len : i
      def f64 span=step,bw=span-6.0*u,bh=brush ? 36.0*u : row-6.0*u
      def int column=k%5
      def int line=brush ? rows : int(k/5)
      def f64 left=x+15.0*u+span*float(column),top=y+49.0*u+row*float(line)+(brush ? 42.0*u*float(int(k/5)) : 0.0)
      def str label=brush ? to_str(tools[k]) : to_str(items[k]["name"])
      def bool chosen=brush ? d.get("brush","Block")==label : int(d.get("mine_material",0))==k
      def bool hot=mx>=left && mx<=left+bw && my>=top && my<=top+bh
      if brush { rects=rects.append([left,top,left+bw,top+bh,"brush",label]) }
      else { rects=rects.append([left,top,left+bw,top+bh,"block",k]) }
      gfx.draw_rect_rounded_sdf(left,top,bw,bh,9.0*u,hot ? [0.14,0.24,0.29,1.0] : (chosen ? [0.075,0.185,0.184,1.0] : [0.072,0.101,0.14,1.0]))
      if chosen || hot { gfx.draw_rect_rounded_sdf_outline(left,top,bw,bh,9.0*u,1.6*u,hot ? ink : accent) }
      if !brush { _cube_icon(left+bw*0.5-18.0*u,top+8.0*u,36.0*u,items[k]["color"]) }
      def f64 tw=float(gfx.measure_text_fast(font,label)[0])
      gfx.draw_text(font,label,left+(bw-tw)*0.5,top+(brush ? (bh-t)*0.5 : bh-t-7.0*u),chosen ? accent : ink)
      if hot && brush { caption=to_str(stamps.hints[k]) }
   }
   ;; Use the empty end of the material grid for exact brush widths.
   ;; Picking a size keeps the palette open for the next shape selection.
   if world {
      for radius in [1,2,3] {
         def int k=items.len+radius-1,n=radius*2+1
         def f64 a=x+15.0*u+step*float(k%5),b=y+49.0*u+row*float(int(k/5))
         def f64 bw=step-6.0*u,bh=row-6.0*u
         def bool hot=mx>=a && mx<=a+bw && my>=b && my<=b+bh
         def bool chosen=int(d.get("brush_radius",2))==radius
         def tint=hot ? ink : (chosen ? accent : dim)
         rects=rects.append([a,b,a+bw,b+bh,"size",radius])
         gfx.draw_rect_rounded_sdf(a,b,bw,bh,9.0*u,chosen ? [0.075,0.185,0.184,1.0] : [0.072,0.101,0.14,1.0])
         if chosen || hot { gfx.draw_rect_rounded_sdf_outline(a,b,bw,bh,9.0*u,1.6*u,tint) }
         for j in range(n) { for i in range(n) {
               gfx.draw_rect(a+bw*0.5+(float(i-radius)*5.0-1.8)*u,b+(26.0+float(j-radius)*5.0)*u,3.6*u,3.6*u,tint)
            } }
         def label="Size "+to_str(n)
         gfx.draw_text(font,label,a+(bw-float(gfx.measure_text_fast(font,label)[0]))*0.5,b+bh-t-7.0*u,tint)
         if hot { caption="Brush width in blocks   /   "+bindings.play_hint(key.KEY_R,pad.Y,pad.hints())+" to cycle" }
      }
      def f64 gy=y+height-78.0*u
      gfx.draw_text(font,"Preview",x+17.0*u,gy+(32.0*u-t)*0.5,dim)
      for mode in range(3) {
         def f64 gx=x+(124.0+142.0*float(mode))*u,gw=136.0*u,gh=32.0*u
         def bool hot=mx>=gx && mx<=gx+gw && my>=gy && my<=gy+gh
         def bool chosen=int(d.get("brush_guide",0))==mode
         def list tint=hot ? ink : (chosen ? accent : dim)
         rects=rects.append([gx,gy,gx+gw,gy+gh,"guide",mode])
         gfx.draw_rect_rounded_sdf(gx,gy,gw,gh,8.0*u,chosen ? [0.075,0.185,0.184,1.0] : [0.072,0.101,0.14,1.0])
         if chosen || hot { gfx.draw_rect_rounded_sdf_outline(gx,gy,gw,gh,8.0*u,1.6*u,tint) }
         if mode!=0 { _=_glyph(mode==1 ? "block-cut" : "block-add",gx+20.0*u,gy+6.0*u,20.0*u,mode==1 ? [1.0,0.51,0.38,1.0] : accent) }
         gfx.draw_text(font,["Both","Cut","Place"][mode],gx+48.0*u,gy+(gh-t)*0.5,tint)
         if hot { caption="Changes the guide only. Both buttons still work." }
      }
   }
   _inspect_rects=rects
   gfx.draw_text(font,caption,x+18.0*u,y+height-t-12.0*u,dim)
   gfx.draw_circle(mx,my,5.0*u,[0.015,0.026,0.034,0.95])
   gfx.draw_circle(mx,my,3.0*u,ink)
}

fn _inspect(dict state,any font,f64 w,f64 h,f64 scale,list vp=[]) {
   def ins=state["inspect"],d=state["drill"]
   def int held=_display_slot(d)
   _inspect_size=[w,h]
   mut list rects=[]
   def f64 text=gfx.font_line_height(int(font))
   def str gun=attach.is_gun(held) ? to_str(d["tools"][held]["name"]) : "Nothing to fit"
   ;; Right side of the screen: the gun is presented left of centre.
   ;; Reserve space for the actual font even in a short docked viewport.
   def f64 u=min(scale,min(w/730.0,max(0.5,(h-8.0*text-22.0)/490.0)))
   def f64 x0=w-700.0*u
   ;; Put the finish swatches under the magazine cards.
   def list columns=[held==0 || held==attach.SMG ? ["Optic"] : ["Optic","Stock"],["Muzzle"],["Rail","Magazine","Finish"]]
   mut f64 rows=0.0
   for col in columns {
      mut f64 n=0.0
      for m in col {
         n+=(text+14.0*u)/(36.0*u)
         for o in attach.options(to_str(m)) { if attach.takes(o,held) { n+=1.0 } }
      }
      if n>rows { rows=n }
   }
   def f64 panel=5.0*text+86.0*u+rows*36.0*u
   def f64 y0=(h-panel)*0.5+16.0*u
   gfx.draw_rect(_px(x0-18.0*u),_px(y0-16.0*u),_px(692.0*u),_px(panel),_ink(0.018,0.023,0.042,0.96))
   gfx.draw_rect(_px(x0-18.0*u),_px(y0-16.0*u),_px(692.0*u),_px(2.0*u),gui.accent())
   gfx.draw_text(font,gun+"   /   Attachments      "+to_str(int(d.get("credits",0)))+" cr",x0,y0,gui.theme_color("text"))
   def f64 hy=y0+text+6.0*u
   if pad.hints() {
      def str hint="D-pad or right stick to select"
      gfx.draw_text(font,hint,x0,hy,gui.theme_color("text_dim"))
      def f64 next=legend(font,pad.A,"Fit or buy",x0+float(gfx.measure_text_plain(int(font),hint))+18.0*u,hy,u,false)
      _=legend(font,pad.B,"Close",next,hy,u,false)
   } else {
      gfx.draw_text(font,"Click to fit or buy    "+bindings.play_hint(key.KEY_T,pad.UP,false)+"  Close",x0,hy,gui.theme_color("text_dim"))
   }
   if !attach.is_gun(held) { _inspect_rects=[] return }
   def pick=inspect_pick(state)
   def f64 cw=208.0*u,ch=30.0*u,gap=6.0*u
   mut f64 cx=x0
   for col in columns {
      mut f64 top=y0+2.0*text+24.0*u
      for mount_any in col {
         def str mount=to_str(mount_any)
         gfx.draw_text(font,mount,cx,top,gui.accent())
         def str now=to_str(attach.fitted(d,held,mount)["name"])
         mut f64 cy=top+text+8.0*u
         for o in attach.options(mount) {
            if !attach.takes(o,held) { continue }
            def str name=to_str(o["name"])
            def bool on=name==now,hover=pick.len==2 && to_str(pick[0])==mount && to_str(pick[1])==name
            _card(cx+(hover ? 6.0*u : 0.0),cy,cw,ch,6.0*u,on || hover)
            def f64 tool=float(o.get("tool",0))
            def bool paint=o.contains("paint")
            if paint {
               def list rgb=o["paint"]
               gfx.draw_rect(_px(cx+(hover ? 18.0 : 12.0)*u),_px(cy+9.0*u),_px(12.0*u),_px(12.0*u),
                  [sqrt(float(rgb[0])),sqrt(float(rgb[1])),sqrt(float(rgb[2])),1.0])
            }
            gfx.draw_text(font,name,cx+((hover ? 18.0 : 12.0)+(paint ? 18.0 : 0.0))*u,cy+(ch-text)*0.5,gui.theme_color(on ? "text" : "text_dim"))
            def int cost=attach.price(o,held)
            if tool>0.0 {
               def str tag="tool"
               def f64 tw=float(gfx.measure_text_fast(font,tag)[0])
               gfx.draw_text(font,tag,cx+cw-tw-10.0*u,cy+(ch-text)*0.5,gui.accent())
            } elif cost>0 && !attach.owned(d,name) {
               ;; Locked: its price, dim when the credits do not reach it.
               def str tag=to_str(cost)
               def f64 tw=float(gfx.measure_text_fast(font,tag)[0])
               gfx.draw_text(font,tag,cx+cw-tw-10.0*u,cy+(ch-text)*0.5,gui.theme_color(int(d.get("credits",0))>=cost ? "text" : "text_dim"))
            }
            if on { gfx.draw_rect(_px(cx+3.0*u),_px(cy+5.0*u),_px(2.0*u),_px(ch-10.0*u),gui.accent()) }
            rects=rects.append([cx,cy,cx+cw,cy+ch,mount,name])
            cy+=ch+gap
         }
         top=cy+6.0*u
      }
      cx+=cw+14.0*u
   }
   _inspect_rects=rects
   ;; Stats: the fitted build, and what the card under the cursor would change.
   def f64 sw=148.0*u
   mut int meter=0
   def f64 baseline=y0+2.0*text+32.0*u+rows*36.0*u
   gfx.draw_rect(_px(x0),_px(baseline-9.0*u),_px(652.0*u),1.0,gui.theme_color_alpha("text",0.18))
   for row in [["damage","Damage",false],["recoil","Recoil",true],["spread","Hip spread",true],["flash","Muzzle flash",true],["noise","Report",true],["aim","Aim speed",false],["capacity","Magazine",false]] {
      def str key=to_str(row[0])
      def f64 now=attach.stat(d,held,key)
      mut f64 next=now
      if pick.len==2 {
         def str mount=to_str(pick[0])
         mut dict hov={}
         for o in attach.options(mount) { if to_str(o["name"])==to_str(pick[1]) { hov=o } }
         next=now-float(attach.fitted(d,held,mount).get(key,0.0))+float(hov.get(key,0.0))
      }
      def f64 sx=x0+float(meter%4)*167.0*u
      def f64 sy=baseline+(meter>=4 ? text+18.0*u : 0.0)
      _stat_bar(font,sx,sy,sw,u,to_str(row[1]),now,next,bool(row[2]))
      meter+=1
   }
   _mount_labels(d,font,vp,w,h,u,pick.len==2 ? to_str(pick[0]) : "")
   ;; Cursor.
   def f64 mx=w*0.5+float(ins.get("x",0.0)),my=h*0.5+float(ins.get("y",0.0))
   gfx.draw_circle(mx,my,7.0*u,[0.0,0.0,0.0,0.55],24)
   gfx.draw_circle(mx,my,4.5*u,[0.95,0.97,1.0,1.0],24)
}

;; Speed lines: thin streaks that stream out from the point the player is
;; heading for once they move faster than a run (falls, slides, the
;; grapple, wings). Each streak has a fixed angle and phase; the focus
;; slides sideways with strafing speed so the streaks lean into the motion.
mut f64 _streak_clock=0.0
mut f64 _streak_mix=0.0
mut int _streak_on= -1

fn _hash01(int k) f64 { float(((k*1103515245+12345)>>8)&65535)/65535.0 }

fn _speed_lines(dict body,f64 w,f64 h,f64 u) {
   def f64 dt=min(0.05,gfx.get_frame_time())
   def f64 vx=float(body.get("vx",0.0)),vy=float(body.get("vy",0.0)),vz=float(body.get("vz",0.0))
   def f64 speed=sqrt(vx*vx+vy*vy+vz*vz)
   ;; Thin air leaves no streaks: they fade out on the way to space.
   def f64 thin=min(1.0,max(0.0,(float(body.get("y",0.0))-1200.0)/2300.0))
   def f64 want=min(1.0,max(0.0,(speed-14.0)/26.0))*(1.0-thin)
   ;; Rise quickly, fall slower, so a short burst does not flicker.
   _streak_mix+=(want-_streak_mix)*min(1.0,dt*(want>_streak_mix ? 10.0 : 4.0))
   if _streak_mix<0.02 { return }
   _streak_clock+=dt*(0.8+speed*0.12)
   def f64 a=float(body.get("yaw",0.0))*0.01745329252
   def f64 side=(vx*cos(a)+vz*sin(a))/max(speed,0.001)
   def f64 up=vy/max(speed,0.001)
   def f64 cx=w*0.5+side*w*0.22,cy=h*0.5-up*h*0.22
   def f64 reach=sqrt(w*w+h*h)*0.55
   for k in range(40) {
      def f64 ang=_hash01(k*7+1)*6.28318530718
      def f64 phase=_streak_clock*(0.7+0.6*_hash01(k*7+2))+_hash01(k*7+3)
      def f64 t=phase-float(int(phase))
      ;; Streaks start past an inner clear zone and run out off screen.
      def f64 r0=reach*(0.62+0.38*t*t),len=reach*(0.03+0.07*_hash01(k*7+4))*(0.5+_streak_mix)
      def f64 fade=_streak_mix*min(1.0,t*4.0)*min(1.0,(1.0-t)*3.0)*(0.25+0.45*_hash01(k*7+5))
      if fade<0.01 { continue }
      def f64 sx=sin(ang),cy2=cos(ang),thick=high(1.0,(0.8+1.2*_hash01(k*7+6))*u)
      def f64 x0=cx+sx*r0,y0=cy+cy2*r0,x1=cx+sx*(r0+len),y1=cy+cy2*(r0+len)
      ;; A faint dark stroke under the light one keeps streaks readable on sky.
      ;; Kept light: a hint of speed, not a curtain over the view.
      _=gfx.draw_line_fast(x0,y0,x1,y1,thick+2.0*u,gfx.color_pack(0.02,0.03,0.06,fade*0.05))
      _=gfx.draw_line_fast(x0,y0,x1,y1,thick,gfx.color_pack(0.95,0.98,1.0,fade*0.26))
   }
}

fn _shade(f64 hp) list { [1.0-0.62*hp,0.30+0.58*hp,0.22+0.06*hp] }

;; Health of a recently hit target, as a 2D bar pinned over its head on
;; screen: dark plate, white trail that drains behind the fill, colour from
;; red to green. Fades out over its last half second.
fn _target_bars(dict d,list vp,f64 w,f64 h,f64 u) {
   if vp.len<18 { return }
   for target in d.get("targets",[]) {
      def f64 shown=float(target.get("shown",0.0))
      def f64 hp=float(target.get("hp",100.0))/100.0
      def f64 trail=float(target.get("trail",hp))
      target["trail"]=trail>hp ? trail-(trail-hp)*0.06-0.002 : hp
      if shown<=0.0 || target.get("down",false) { continue }
      def home=target["home"]
      def at=gizmo.project_point(vp,w,h,float(home[0]),float(target.get("ground",0.0))+2.02,float(home[1]))
      if !is_list(at) || at.len<2 { continue }
      def f64 fade=shown*2.0<1.0 ? shown*2.0 : 1.0
      def f64 bw=_px(58.0*u),bh=_px(5.0*u)
      def f64 x=_px(float(at[0])-bw*0.5),y=_px(float(at[1])-bh*0.5)
      def f64 fill=hp<0.0 ? 0.0 : (hp>1.0 ? 1.0 : hp)
      def f64 tail=trail<fill ? fill : (trail>1.0 ? 1.0 : trail)
      gfx.draw_rect(x-1.0,y-1.0,bw+2.0,bh+2.0,_ink(0.02,0.025,0.03,0.72*fade))
      if tail>fill { gfx.draw_rect(x+_px(bw*fill),y,_px(bw*(tail-fill)),bh,_ink(0.95,0.93,0.88,0.80*fade)) }
      def tone=_shade(fill)
      if fill>0.0 { gfx.draw_rect(x,y,_px(bw*fill),bh,[float(tone[0]),float(tone[1]),float(tone[2]),0.95*fade]) }
      ;; Quarter ticks keep the bar readable at a glance.
      for k in [1,2,3] { gfx.draw_rect(x+_px(bw*0.25*float(k)),y,1.0,bh,_ink(0.02,0.025,0.03,0.55*fade)) }
   }
}

;; Damage numbers over the hit point: they rise 0.35 m and fade. A
;; headshot is red, the killing blow larger and gold.
fn _pops(dict d,any font,any big,list vp,f64 w,f64 h,f64 u) {
   def pops=d.get("pops",[])
   if pops.len==0 || vp.len<18 { return }
   def f64 dt=gfx.get_frame_time()
   for p in pops {
      def f64 t=float(p["t"])
      if t<=0.0 { continue }
      p["t"]=t-dt
      def f64 age=1.0-t/0.9
      def at=p["at"]
      def xy=gizmo.project_point(vp,w,h,float(at[0]),float(at[1])+0.35*age,float(at[2]))
      if !is_list(xy) || xy.len<2 { continue }
      def f64 fade=t<0.3 ? t/0.3 : 1.0
      def bool kill=p["kill"],head=p["head"]
      def str n=to_str(int(float(p["n"])+0.5))
      def any face=kill ? big : font
      def f64 tw=float(gfx.measure_text_fast(face,n)[0])
      def f64 x=_px(float(xy[0])-tw*0.5),y=_px(float(xy[1])-14.0*u*age)
      def tone=kill ? [1.0,0.80,0.30,fade] : (head ? [1.0,0.32,0.26,fade] : [1.0,1.0,1.0,fade])
      gfx.draw_text(face,n,x+1.0,y+1.0,[0.0,0.0,0.0,0.55*fade])
      gfx.draw_text(face,n,x,y,tone)
   }
}

;; Takedowns in the top left, clear of the stats panel: weapon, then what
;; fell. Lines fade in their last half second.
fn _feed(dict d,any font,f64 u,f64 below=0.0) {
   def lines=d.get("feed",[])
   if lines.len==0 { return }
   def f64 dt=gfx.get_frame_time(),text=gfx.font_line_height(int(font))
   mut f64 y=_px(18.0*u+below)
   for line in lines {
      def f64 t=float(line["t"])
      if t<=0.0 { continue }
      line["t"]=t-dt
      def f64 fade=t<0.5 ? t/0.5 : 1.0
      def str by=to_str(line["by"]),what=to_str(line["what"])
      def str mark=line["head"] ? "  headshot  " : "  >  "
      def f64 bw=float(gfx.measure_text_fast(font,by)[0]),mw=float(gfx.measure_text_fast(font,mark)[0]),ww=float(gfx.measure_text_fast(font,what)[0])
      def f64 pad=10.0*u,total=bw+mw+ww+2.0*pad,x=_px(18.0*u)
      _card(x,y,total,text+10.0*u,6.0*u,false)
      gfx.draw_text(font,by,x+pad,y+5.0*u,[1.0,1.0,1.0,fade])
      gfx.draw_text(font,mark,x+pad+bw,y+5.0*u,line["head"] ? [1.0,0.36,0.28,fade] : [0.75,0.78,0.82,fade])
      gfx.draw_text(font,what,x+pad+bw+mw,y+5.0*u,[1.0,0.86,0.40,fade])
      y+=text+16.0*u
   }
}

;; Grenades carried: three small pips beside the health card, olive when
;; carried, a dim outline when thrown and coming back.
fn _ink(f64 r,f64 g,f64 b,f64 a) int {
   "The packed colour draw_rect makes of [r,g,b,a], without building the list."
   (int(r*255.0)&255)|((int(g*255.0)&255)<<8)|((int(b*255.0)&255)<<16)|((int(a*255.0)&255)<<24)
}

fn _nades(dict d,f64 left,f64 bottom,f64 u) {
   def int have=int(d.get("nades",3)),stuns=int(d.get("stuns",2))
   def f64 s=_px(9.0*u),x0=left+204.0*u,y=_px(bottom-s-6.0*u)
   mut int k=0
   while k<3 {
      def f64 x=_px(x0+float(k)*(s+5.0*u))
      gfx.draw_rect(x-1.0,y-1.0,s+2.0,s+2.0,_ink(0.0,0.0,0.0,0.45))
      gfx.draw_rect(x,y,s,s,k<have ? _ink(0.50,0.62,0.34,0.95) : _ink(0.30,0.32,0.30,0.45))
      k+=1
   }
   ;; Stun grenades: two pale pips after a gap.
   k=0
   while k<2 {
      def f64 x=_px(x0+float(3+k)*(s+5.0*u)+6.0*u)
      gfx.draw_rect(x-1.0,y-1.0,s+2.0,s+2.0,_ink(0.0,0.0,0.0,0.45))
      gfx.draw_rect(x,y,s,s,k<stuns ? _ink(0.86,0.90,0.96,0.95) : _ink(0.30,0.32,0.30,0.45))
      k+=1
   }
   ;; Remote charges: two amber pips after another gap; the one out blinks.
   def int charges=int(d.get("charges",2))
   def bool out=int(d.get("charge_out",0))!=0
   k=0
   while k<2 {
      def f64 x=_px(x0+float(5+k)*(s+5.0*u)+12.0*u)
      gfx.draw_rect(x-1.0,y-1.0,s+2.0,s+2.0,_ink(0.0,0.0,0.0,0.45))
      def bool live=out && k==charges
      gfx.draw_rect(x,y,s,s,k<charges ? _ink(0.92,0.58,0.16,0.95) : (live ? _ink(0.95,0.22,0.12,0.95) : _ink(0.30,0.32,0.30,0.45)))
      k+=1
   }
   ;; Smoke: two slate blue pips.
   def int smokes=int(d.get("smokes",2))
   k=0
   while k<2 {
      def f64 x=_px(x0+float(7+k)*(s+5.0*u)+18.0*u)
      gfx.draw_rect(x-1.0,y-1.0,s+2.0,s+2.0,_ink(0.0,0.0,0.0,0.45))
      gfx.draw_rect(x,y,s,s,k<smokes ? _ink(0.52,0.66,0.80,0.95) : _ink(0.30,0.32,0.30,0.45))
      k+=1
   }
}

fn _flashed(dict d,f64 w,f64 h) {
   ;; A stun grenade seen: the screen whites out, then clears.
   def f64 a=float(d.get("flashed",0.0))
   if a<=0.001 { return }
   gfx.draw_rect(0.0,0.0,w,h,_ink(1.0,1.0,0.97,low(0.96,a*a*(3.0-2.0*a)+0.15*a)))
}

;; Frame rate averaged over about half a second, so it reads steadily.
mut f64 _fps_time=0.0
mut int _fps_frames=0
mut f64 _fps_shown=0.0

fn _fps(any font,f64 w,f64 u) {
   _fps_time+=gfx.get_frame_time()
   _fps_frames+=1
   if _fps_time>=0.5 { _fps_shown=float(_fps_frames)/_fps_time _fps_time=0.0 _fps_frames=0 }
   def str label=to_str(int(_fps_shown+0.5))+" fps"
   def f64 tw=float(gfx.measure_text_fast(font,label)[0]),text=gfx.font_line_height(int(font))
   def f64 x=_px(18.0*u),y=_px(8.0*u)
   gfx.draw_rect(x-6.0*u,y-2.0*u,tw+12.0*u,text+4.0*u,_ink(0.0,0.0,0.0,0.45))
   def tone=_fps_shown>=55.0 ? [0.55,1.0,0.60,1.0] : (_fps_shown>=30.0 ? [1.0,0.85,0.40,1.0] : [1.0,0.45,0.40,1.0])
   gfx.draw_text(font,label,x,y,tone)
}

;; Lane drill: the lane, the countdown or time left, the score, and the
;; lane's best; the result stays up for a few seconds after the run.
fn _drill(dict d,any font,any big,f64 w,f64 u,f64 top=0.0) {
   def run=d.get("drill",{})
   if run.len==0 { return }
   def int lane=int(run["lane"])
   def best=d.get("drill_best",[0,0,0,0])
   def f64 count=float(run["count"]),left=float(run["time"]),result=float(run["result"])
   mut str head=to_str(drill.LANES[lane][0])
   mut str line=""
   if result>0.0 {
      head=head+(run.get("best",false) ? "  new best" : "  done")
      line=to_str(run["score"])+" points   "+to_str(run["heads"])+" headshots   best "+to_str(best[lane])
   } elif count>0.0 {
      line="Get ready  "+to_str(int(count)+1)
   } else {
      line=to_str(int(left*10.0)/10)+"."+to_str(int(left*10.0)%10)+" s   "+to_str(run["score"])+" points   best "+to_str(best[lane])
   }
   def f64 text=gfx.font_line_height(int(font))
   def f64 hw=float(gfx.measure_text_fast(font,head)[0]),lw=float(gfx.measure_text_fast(font,line)[0])
   def f64 cw=(hw>lw ? hw : lw)+28.0*u,x=w*0.5-cw*0.5,y=_px(top>0.0 ? top : 18.0*u)
   _card(x,y,cw,2.0*text+20.0*u,6.0*u,result>0.0)
   gfx.draw_text(font,head,w*0.5-hw*0.5,y+6.0*u,[1.0,0.86,0.40,1.0])
   gfx.draw_text(font,line,w*0.5-lw*0.5,y+10.0*u+text,[1.0,1.0,1.0,1.0])
}

;; Heading strip at the top centre: yaw 0 faces -Z, which reads as north.
;; Cardinal letters every 45 degrees, ticks every 15, and markers for the
;; checkpoints (green for the current one) and the drill start pads. A
;; marker behind the strip's range pins to its nearer edge, dimmed.
fn _bearing(f64 bx,f64 bz,f64 x,f64 z) f64 { atan2(x-bx,bz-z)*57.29578 }

fn _wrap(f64 a) f64 {
   mut f64 r=a
   while r>180.0 { r-=360.0 }
   while r< -180.0 { r+=360.0 }
   r
}

mut list<str> _points=["N","NE","E","SE","S","SW","W","NW"]
mut list _mark_list=[]
mut list _mark_spots=[]
mut int _mark_at= -1
mut bool _mark_held=false
mut bool _mark_halls=false

fn _compass_marks(int at,bool held) list {
   "Checkpoints, drill mats and the yard point as [x, z, colour]; rebuilt when one lights up."
   def list spots=pickups.checkpoints()
   if _mark_list.len>0 && _mark_spots==spots && _mark_at==at && _mark_held==held && _mark_halls==island.halls() { return _mark_list }
   mut list marks=[]
   mut int i=0
   for c in spots {
      marks=marks.append([float(c[0]),float(c[2]),i==at ? [0.45,1.0,0.55] : [0.85,0.70,0.40]])
      i+=1
   }
   ;; The drill mats and the yard point are in the training wing (lab only).
   if island.halls() {
      for i in range(drill.LANES.len) { marks=marks.append([drill.pad_x(),drill.lane_z(i),[1.0,0.62,0.22]]) }
      def point=capture.point()
      marks=marks.append([float(point[0]),float(point[2]),held ? [0.45,1.0,0.55] : [0.45,0.75,1.0]])
   }
   _mark_list=marks _mark_spots=spots _mark_at=at _mark_held=held _mark_halls=island.halls()
   marks
}

fn _compass(dict state,any font,f64 w,f64 u) f64 {
   def body=state.get("player",{})
   if body.len==0 { return 0.0 }
   def f64 yaw=float(body.get("yaw",0.0)),bx=float(body.get("x",0.0)),bz=float(body.get("z",0.0))
   def f64 text=gfx.font_line_height(int(font))
   def f64 span=150.0,sw=_px(340.0*u),sh=_px(text+12.0*u),cx=_px(w*0.5),x0=_px(cx-sw*0.5),y=_px(8.0*u)
   _card(x0,y,sw,sh,7.0*u,false)
   mut int k=0
   while k<24 {
      def f64 rel=_wrap(float(k)*15.0-yaw)
      if abs(rel)<=span*0.5 {
         def f64 x=_px(cx+rel/span*sw)
         def f64 edge=1.0-abs(rel)/(span*0.5)
         def f64 fade=edge<0.25 ? edge/0.25 : 1.0
         if k%3==0 {
            def str n=_points[k/3]
            def f64 tw=float(gfx.measure_text_fast(font,n)[0])
            gfx.draw_text(font,n,_px(x-tw*0.5)+1.0,y+7.0*u,[0.0,0.0,0.0,0.6*fade])
            gfx.draw_text(font,n,_px(x-tw*0.5),y+6.0*u,k==0 ? [1.0,0.45,0.36,fade] : [1.0,1.0,1.0,0.92*fade])
         } else {
            gfx.draw_rect(x,y+sh-8.0*u,1.0,6.0*u,_ink(1.0,1.0,1.0,0.7*fade))
         }
      }
      k+=1
   }
   def d=state.get("drill",{})
   def int at=int(d.get("checkpoint",-1))
   def list marks=_compass_marks(at,float(d.get("capture",{}).get("held",0.0))>0.0)
   for m in marks {
      def f64 rel=_wrap(_bearing(bx,bz,float(m[0]),float(m[1]))-yaw)
      def bool off=abs(rel)>span*0.5
      def f64 shown=off ? (rel<0.0 ? -span*0.5 : span*0.5) : rel
      def f64 x=_px(cx+shown/span*sw),s=_px(5.0*u)
      def tone=m[2]
      gfx.draw_rect(x-s*0.5,y+sh+2.0*u,s,s,_ink(float(tone[0]),float(tone[1]),float(tone[2]),off ? 0.35 : 0.95))
   }
   gfx.draw_rect(cx-1.0,y,2.0,4.0*u,_ink(1.0,1.0,1.0,0.95))
   y+sh+8.0*u
}

;; Point capture: while taking it, the share and a bar (amber, or dim
;; under fire); once taken, how long it holds and the time it took.
fn _capture(dict d,any font,f64 w,f64 u,f64 top) {
   def c=d.get("capture",{})
   if c.len==0 { return }
   def f64 fill=float(c["fill"]),held=float(c["held"])
   if held<=0.0 && fill<=0.0 && !c["inside"] { return }
   mut str head="Yard point"
   mut str line=""
   if held>0.0 {
      head="Yard point taken"
      line="in "+to_str(int(float(c["last"])*10.0)/10)+"."+to_str(int(float(c["last"])*10.0)%10)+" s   best "+to_str(int(float(c["best"])*10.0)/10)+"."+to_str(int(float(c["best"])*10.0)%10)+" s   resets in "+to_str(int(held)+1)+" s"
   } else {
      line=(c.get("watched",false) ? "Under fire  " : "Capturing  ")+to_str(int(fill*100.0))+"%"
   }
   def f64 text=gfx.font_line_height(int(font))
   def f64 hw=float(gfx.measure_text_fast(font,head)[0]),lw=float(gfx.measure_text_fast(font,line)[0])
   def f64 cw=high(hw,high(lw,200.0*u))+28.0*u,x=_px(w*0.5-cw*0.5),y=_px(top>0.0 ? top : 18.0*u)
   _card(x,y,cw,2.0*text+28.0*u,6.0*u,held>0.0)
   gfx.draw_text(font,head,_px(w*0.5-hw*0.5),y+6.0*u,held>0.0 ? [0.45,1.0,0.55,1.0] : [1.0,0.86,0.40,1.0])
   gfx.draw_text(font,line,_px(w*0.5-lw*0.5),y+10.0*u+text,[1.0,1.0,1.0,1.0])
   if held<=0.0 {
      def f64 bw=cw-28.0*u,bx=x+14.0*u,by=_px(y+16.0*u+2.0*text)
      gfx.draw_rect(bx,by,bw,4.0*u,_ink(0.0,0.0,0.0,0.5))
      gfx.draw_rect(bx,by,bw*fill,4.0*u,c.get("watched",false) ? [0.85,0.45,0.25,0.95] : [1.0,0.62,0.22,0.95])
   }
}

;; Experience: "+XP" toasts to the right of the reticle, newest on top,
;; and for 4 s after an award a slim level bar at the bottom centre with
;; the level and the credits. A new level flashes the bar white.
fn _xp(dict d,any font,f64 w,f64 h,f64 u,f64 bottom) {
   def list live=progress.toasts(d,gfx.get_frame_time())
   def f64 text=gfx.font_line_height(int(font))
   mut f64 ty=_px(h*0.5+22.0*u)
   for t in live {
      def f64 left=float(t["t"]),fade=left<0.4 ? left/0.4 : 1.0,rise=(1.8-left)*6.0*u
      def str line="+"+to_str(t["n"])+" XP  "+to_str(t["why"])
      def f64 x=_px(w*0.5+46.0*u)
      gfx.draw_text(font,line,x+1.0,ty-rise+1.0,[0.0,0.0,0.0,0.55*fade])
      gfx.draw_text(font,line,x,ty-rise,[1.0,0.86,0.40,fade])
      ty+=text+2.0*u
   }
   def f64 show=progress.shown(d)
   if show<=0.0 { return }
   def lv=progress.level(d)
   def f64 share=float(lv[1])/high(1.0,float(lv[2])),flash=float(d.get("level_up",0.0))
   def f64 bw=_px(260.0*u),bx=_px(w*0.5-bw*0.5),by=_px(bottom-4.0*u)
   gfx.draw_rect(bx-1.0,by-1.0,bw+2.0,4.0*u+2.0,_ink(0.0,0.0,0.0,0.5*show))
   gfx.draw_rect(bx,by,bw*share,4.0*u,flash>0.0 ? _ink(1.0,1.0,1.0,show) : _ink(1.0,0.78,0.30,0.95*show))
   def str left="Level "+to_str(lv[0]),right=to_str(lv[3])+" credits"
   gfx.draw_text(font,left,bx+1.0,by-text-3.0*u+1.0,[0.0,0.0,0.0,0.55*show])
   gfx.draw_text(font,left,bx,by-text-3.0*u,[1.0,1.0,1.0,show])
   def f64 rw=float(gfx.measure_text_fast(font,right)[0])
   gfx.draw_text(font,right,bx+bw-rw+1.0,by-text-3.0*u+1.0,[0.0,0.0,0.0,0.55*show])
   gfx.draw_text(font,right,bx+bw-rw,by-text-3.0*u,[1.0,0.86,0.40,show])
}

;; Running power-ups as chips above the XP strip: a coloured mark, the
;; name and the seconds left.
fn _buffs(dict d,dict body,any font,f64 w,f64 u,f64 bottom) {
   def f64 speed=float(body.get("boost",0.0)),power=float(d.get("power",0.0)),leap=float(body.get("leap",0.0)),armour=float(d.get("armour",0.0))
   if speed<=0.0 && power<=0.0 && leap<=0.0 && armour<=0.0 { return }
   def f64 text=gfx.font_line_height(int(font))
   mut list chips=[]
   if speed>0.0 { chips=chips.append(["Speed  "+to_str(int(speed)+1),[1.0,0.70,0.25,1.0]]) }
   if power>0.0 { chips=chips.append(["Power  "+to_str(int(power)+1),[0.78,0.42,1.0,1.0]]) }
   if leap>0.0 { chips=chips.append(["Jump  "+to_str(int(leap)+1),[0.45,1.0,0.85,1.0]]) }
   if armour>0.0 { chips=chips.append(["Armour  "+to_str(int(armour)+1),[0.92,0.92,0.98,1.0]]) }
   mut f64 total=0.0
   for c in chips { total+=float(gfx.measure_text_fast(font,to_str(c[0]))[0])+30.0*u }
   mut f64 x=_px(w*0.5-total*0.5)
   def f64 y=_px(bottom-text-44.0*u)
   for c in chips {
      def str label=to_str(c[0])
      def f64 cw=float(gfx.measure_text_fast(font,label)[0])+24.0*u
      _card(x,y,cw,text+8.0*u,5.0*u,false)
      def tone=c[1]
      gfx.draw_rect(x+7.0*u,y+text*0.5,6.0*u,6.0*u,_ink(float(tone[0]),float(tone[1]),float(tone[2]),1.0))
      gfx.draw_text(font,label,x+17.0*u,y+4.0*u,[1.0,1.0,1.0,1.0])
      x+=cw+6.0*u
   }
}

fn _charge_bar(f64 share,f64 cx,f64 cy,f64 u) {
   if share<=0.0 { return }
   def f64 bw=_px(72.0*u),bh=_px(4.0*u),bx=_px(cx-36.0*u),by=_px(cy+24.0*u)
   gfx.draw_rect(bx-1.0,by-1.0,bw+2.0,bh+2.0,_ink(0.0,0.0,0.0,0.55))
   gfx.draw_rect(bx,by,bw*share,bh,share>=0.999 ? _ink(1.0,1.0,1.0,0.95) : _ink(1.0,0.62,0.22,0.95))
}

;; HUD sway: the corner panels lag a turn or a rise by a few pixels and
;; spring back (about 0.1 s), so the interface feels carried rather than
;; painted on. A fast turn moves them up to 8 units against it; rising or
;; falling, up to 6. NY_HUD_SWAY=0 turns it off.
mut f64 _sway_x=0.0
mut f64 _sway_y=0.0
mut f64 _sway_yaw=0.0
mut f64 _sway_t= -1.0
mut int _sway_on= -1

fn _sway(dict d,dict body,f64 u) {
   if _sway_on<0 { _sway_on=common.env_trim("NY_HUD_SWAY")=="0" ? 0 : 1 }
   if _sway_on==0 || !tuning.hud_sway { _sway_x=0.0 _sway_y=0.0 return }
   def f64 t=float(d.get("lab_time",0.0)),yaw=float(body.get("yaw",0.0))
   mut f64 dt=t-_sway_t
   if _sway_t<0.0 || dt<0.0 || dt>0.25 { dt=0.0 }
   _sway_t=t
   mut f64 turn=_wrap(yaw-_sway_yaw)
   _sway_yaw=yaw
   if dt<=0.0 { return }
   ;; A spawn or a recall sets the yaw outright: not a turn.
   if turn>45.0 || turn< -45.0 { turn=0.0 }
   ;; Degrees a second to units: 160 deg/s reaches the 8-unit cap.
   mut f64 tx= -turn/dt*0.05
   tx=high(-8.0,low(8.0,tx))*u
   mut f64 ty=float(body.get("vy",0.0))*1.1
   ty=high(-6.0,low(6.0,ty))*u
   def f64 k=low(1.0,12.0*dt)
   _sway_x+=(tx-_sway_x)*k
   _sway_y+=(ty-_sway_y)*k
   if common.env_truthy("NY_HUD_TRACE") { print("[hud] sway",_sway_x,_sway_y,"turn",turn,"dt",dt) }
}

;; The lab bench panel, top left: the contact probe's lines (P) and the
;; physics timeline while it holds a checkpoint (, and .).
fn _bench_panel(dict state,any font,f64 u,f64 top) {
   mut list lines=[]
   def p=state.get("probe",{})
   if is_dict(p) && p.len>0 { lines=suite.probe_lines(p) }
   if lines.len==0 { return }
   def f64 text=gfx.font_line_height(int(font))
   mut f64 wide=0.0
   for l in lines { wide=high(wide,float(gfx.measure_text_fast(font,to_str(l))[0])) }
   def f64 x=24.0*u,y=top+24.0*u,w0=wide+28.0*u,h0=float(lines.len)*(text+4.0*u)+18.0*u
   _card(x,y,w0,h0,10.0*u,false)
   for i in range(lines.len) {
      gfx.draw_text(font,to_str(lines[i]),x+14.0*u,y+9.0*u+float(i)*(text+4.0*u),i==0 ? gui.theme_color("text") : gui.theme_color("text_dim"))
   }
}

fn _pool_exit(dict body,dict d) bool {
   if !body.get("swimming",false) || float(body.get("water_depth",9.0))>1.50 ||
   float(body.get("mantle",0.0))>0.0 || body.get("ctrl",false) { return false }
   def f64 x=float(body["x"]),z=float(body["z"])
   def f=d.get("forward",[])
   if f.len<3 || plan.pool_level(x,z)!=plan.LAB_POOL_LEVEL { return false }
   ;; Show the prompt only when facing a reachable edge.
   plan.pool_level(x+0.70*float(f[0]),z+0.70*float(f[2]))!=plan.LAB_POOL_LEVEL
}

fn draw(dict state,any font,any big,f64 w,f64 h,bool free=false,list vp=[]) {
   "Draw the play interface. Under the free camera it stays, without the aim marks."
   def d=state["drill"],body=state.get("player",_empty_d)
   if state.get("wheel",_empty_d).get("visible",false) && !free {
      def f64 u0=gfx.font_line_height(int(font))/18.0
      _wheel(state,font,w,h,u0)
      return
   }
   if state.get("inspect",_empty_d).get("open",false) && !free {
      if state["inspect"].get("blocks",false) { _creative(state,font,w,h) }
      else { _inspect(state,font,w,h,gfx.font_line_height(int(font))/18.0,vp) }
      return
   }
   def int held=int(d["held"]),near=int(d["near"])
   def int display_held=_display_slot(d)
   def f64 text=gfx.font_line_height(int(font)),u=text/18.0,edge=(w<700.0*u ? 10.0 : 24.0)*u,bottom=h-edge
   if !free {
      if _streak_on<0 { _streak_on=common.env_trim("NY_SPEED_LINES")=="0" ? 0 : 1 }
      if _streak_on==1 && tuning.speed_lines { _speed_lines(body,w,h,u) }
      _pain(state,w,h)
      _flashed(d,w,h)
      _target_bars(d,vp,w,h,u)
      _pops(d,font,big,vp,w,h,u)
   }
   if _show_fps_env<0 { _show_fps_env=common.env_truthy("NY_SHOW_FPS") ? 1 : 0 }
   def bool counter=tuning.show_fps || _show_fps_env==1
   if counter { _fps(font,w,u) }
   _feed(d,font,u,counter ? gfx.font_line_height(int(font))+10.0*u : 0.0)
   def f64 strip=!free && tuning.show_compass ? _compass(state,font,w,u) : 0.0
   _drill(d,font,big,w,u,strip)
   if !free { _bench_panel(state,font,u,strip+(counter ? gfx.font_line_height(int(font))+10.0*u : 0.0)) }
   if !free { _capture(d,font,w,u,strip) }
   if free { _sway_x=0.0 _sway_y=0.0 } else { _sway(d,body,u) }
   def f64 sl=_px(edge+_sway_x),sr=_px(w-edge+_sway_x),sb=_px(bottom+_sway_y)
   _vitals(state,font,sl,sb,u)
   if !free { _xp(d,font,w,h,u,bottom) _buffs(d,body,font,w,u,sb) }
   _nades(d,sl,sb,u)
   def bool building=bool(d.get("mine_active",false))
   if building { _mine_card(d,font,sr,sb,u) }
   elif held>=0 { _weapon(d,font,big,sr,sb,u) }
   _slots(d,font,sr,building ? sb-114.0*u : held>=0 ? sb-84.0*u : sb,u)
   if free { prompt(font,"F5","Walk from here",w*0.5,bottom-text-14.0*u,u) return }
   if state.get("fall",_empty_d).get("arena",0) {
      ;; Knocked out: the countdown to the checkpoint instead of Get up.
      if state.get("vitals",_empty_d).get("out",false) { prompt(font,"",to_str(d.get("post_msg","")),w*0.5,h*0.5+86.0*u,u) }
      else { prompt(font,bindings.play_hint(key.KEY_SPACE,pad.A,pad.hints()),"Get up",w*0.5,bottom-text-14.0*u,u) }
      return
   }
   if _pool_exit(body,d) {
      prompt(font,bindings.play_hint(key.KEY_SPACE,pad.A,pad.hints()),"Climb out",w*0.5,bottom-text-92.0*u,u)
   }
   elif float(d.get("missed",0.0))>0.0 && near>=0 { prompt(font,bindings.play_hint(key.KEY_F,pad.X,pad.hints()),"Missed, try again",w*0.5,h*0.5+86.0*u,u) }
   elif to_str(d.get("control_hint",""))=="" && to_str(d.get("gallery_hint",""))!="" {
      def str hint=to_str(d["gallery_hint"])
      def f64 reserve=w<float(gfx.measure_text_plain(int(font),hint))+600.0*u ? 104.0 : 20.0
      prompt(font,"",hint,w*0.5,bottom-text-reserve*u,u)
   }
   elif to_str(d.get("control_hint",""))!="" { prompt(font,bindings.play_hint(key.KEY_F,pad.X,pad.hints()),to_str(d["control_hint"]),w*0.5,h*0.5+86.0*u,u) }
   elif near>=0 && !d.contains("grab") && float(body.get("aim",0.0))<0.2 { prompt(font,bindings.play_hint(key.KEY_F,pad.X,pad.hints()),"Pick up "+to_str(d["tools"][near]["name"]),w*0.5,h*0.5+86.0*u,u) }
   elif float(d.get("post_msg_time",0.0))>0.0 { prompt(font,"",to_str(d.get("post_msg","")),w*0.5,h*0.5+86.0*u,u) }
   elif d.get("at_post",false) && float(body.get("aim",0.0))<0.2 { prompt(font,(pad.hints() ? "LT+" : "")+bindings.play_hint(key.KEY_U,pad.X,pad.hints()),"Resupply  20 credits",w*0.5,h*0.5+86.0*u,u) }
   elif !building && attach.can_inspect(d) && !state.get("rally_near",false) && float(body.get("aim",0.0))<0.2 &&
   float(d.get("notice_time",0.0))<=0.0 && w>720.0*u && tuning.show_tips {
      prompt(font,bindings.play_hint(key.KEY_T,pad.UP,pad.hints()),"Attachments",w*0.5,bottom-text-14.0*u,u)
   }
   if float(d.get("notice_time",0.0))>0.0 && held>=0 {
      prompt(font,"",d["notice"],w*0.5,h*0.5+62.0*u,u)
   }
   ;; Fists draw no reticle, so their wind-up bar goes here; the katana
   ;; (slot 4) shows its charge in the same place.
   if display_held<0 || display_held==4 { _charge_bar(float(body.get("charge",0.0)),_px(w*0.5),_px(h*0.5),u) }
   if building {
      if int(state.get("shoulder",0))==2 || !bool(d.get("mine_ready",false)) { return }
      def dict target=d.get("mine_aim",{})
      if !tuning.show_reticle { return }
      if target.get("world",false) { _cut_guide(d.get("cut_lines",[]),vp,w,h,u) }
      def bool valid=bool(target.get("can_break",false)) || bool(target.get("can_place",false))
      def tone=valid ? gui.accent() : gui.theme_color_alpha("text",0.55)
      def f64 cx=_px(w*0.5),cy=_px(h*0.5),r=4.0*u
      gfx.draw_line_2d(cx-r,cy,cx+r,cy,[0.0,0.0,0.0,0.65],3.0*u)
      gfx.draw_line_2d(cx,cy-r,cx,cy+r,[0.0,0.0,0.0,0.65],3.0*u)
      gfx.draw_line_2d(cx-r,cy,cx+r,cy,tone,1.0*u)
      gfx.draw_line_2d(cx,cy-r,cx,cy+r,tone,1.0*u)
      return
   }
   if display_held<0 { return }
   if float(body.get("optic",0.0))>0.3 && attach.optic_kind(d,held)>=2 { return }
   ;; Facing the camera there is nothing to aim at: no reticle.
   if int(state.get("shoulder",0))==2 { return }
   def f64 cx=_px(w*0.5),cy=_px(h*0.5)
   if tuning.show_reticle { _reticle(d,body,cx,cy,u) }
   ;; Gravity punt or melee charge: a bar under the reticle fills while the
   ;; trigger is held and turns white when full.
   def f64 punt=d.get("punt_held",false) && attach.mode(d)==attach.GRAVITY ? punt_share(float(d.get("punt_charge",0.0))) : 0.0
   _charge_bar(punt,cx,cy,u)
   if tuning.show_reticle && (tuning.reticle_mode==2 || int(state.get("shoulder",0))==0 || float(body["aim"])>0.15) {
      def f64 r=high(1.0,_px(tuning.reticle_scale*u*1.35))
      sight.begin()
      _notch(cx,cy,2.0*r,2.0*r,1.0)
      _=sight.flush()
   }
}
