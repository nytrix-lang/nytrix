;; The inspector's Debug page, and the same views in play. One list of cards
;; joins the debug pictures of effects/style.ny, the shading views and render
;; targets of editor/inspect/passes.ny and the physics overlays. At most one
;; is on: choosing a second replaces the first, choosing it again goes back.
;;
;; Keys: on the page the letter alone; in play F4 and then the letter, so
;; that no key of the game changes its meaning. F4 twice shows the picture.
module core.os.render.viewer.engine.ui.debugviews(cards,card_for,by_key,active,choose,arm,armed,disarm,said,showing,overlay,tick,speed,set_speed,step_time,draw)
use core
use core.math (sin,cos,floor,max)
use core.str as str
use core.os.time (ticks)
use core.os.render as gfx
use core.os.render.window.consts as key
use core.os.render.viewer.interface.toolkit.gui as gui
use core.os.render.viewer.interface.toolkit.icons as icons
use core.os.render.viewer.engine.ui.tweak as tweak
use core.os.render.viewer.engine.editor.inspect.passes as passes
use core.os.render.viewer.graphics.environment.weather as weather
use core.os.render.viewer.graphics.effects.style as style
use core.os.render.viewer.graphics.lighting as lighting
use core.os.render.viewer.engine.world.parts.effects as effects
use core.os.render.viewer.graphics.voxel.terrain as terrain

def str _ALL="Everywhere"
def str _LAND="The block world"
def str _SKIN="Surfaces"
def str _BODY="Physics"

;; Views that only the block world answers.
def list _BLOCKS=["levels","chunks","kinds","daylight"]

;; Artwork for the views known today; a new one gets the eye.
def dict _ART={"gauge":"tool_ruler","facing":"axis_y","height":"layers","grid":"layout_grid","edges":"wireframe","light":"sun","clip":"alert","detail":"wave_noise",
   "split":"split_view","levels":"collections","chunks":"box","kinds":"color_square","daylight":"cloud","normals":"axis_z","mr":"asset_material","ao":"shading",
   "gi":"reflect","wireframe":"wireframe","meshlets":"meshlets","colliders":"shield","bvh":"tree"}
mut list _cards=[]

fn _free_key(str want,str label,dict taken) str {
   ;; The wanted letter, else the first free one of the name, else any.
   def str all=want+to_str(str.upper(label))+"ABCDEFGHIJKLMNOPQRSTUVWXYZ"
   for i in range(all.len) {
      def str c=str.str_slice(all,i,i+1)
      if c.len==1 && str.byte_at(c,0)>=65 && str.byte_at(c,0)<=90 && !taken.contains(c) { return c }
   }
   ""
}

fn cards() list {
   "[id, group, name, key, description]. Ids start with view:, shade: or phys:."
   if _cards.len>0 { return _cards }
   mut dict taken=dict(32)
   mut list out=[]
   for i in range(1,style.VIEWS.len) {
      def list v=style.VIEWS[i]
      def str id=to_str(v[0]),k=_free_key(to_str(v[1]),to_str(v[2]),taken)
      taken[k]=true
      out=out.append(["view:"+id,_BLOCKS.contains(id) ? _LAND : _ALL,to_str(v[2]),k,to_str(v[3])])
   }
   for row in passes.catalog_for({},false) {
      if row.get("target",false) || row.get("id")=="lit" { continue }
      def str k=_free_key("",to_str(row.get("label")),taken)
      taken[k]=true
      out=out.append(["shade:"+to_str(row.get("id")),_SKIN,to_str(row.get("label")),k,to_str(row.get("description"))])
   }
   for p in [["colliders","Colliders","The shapes that things really bump into"],["bvh","Tree","Boxes in boxes: how the thing you touch is found"]] {
      def str k=_free_key("",to_str(p[1]),taken)
      taken[k]=true
      out=out.append(["phys:"+to_str(p[0]),_BODY,to_str(p[1]),k,to_str(p[2])])
   }
   _cards=own(out)
   _cards
}

fn card_for(str id) list {
   for c in cards() { if to_str(c[0])==id { return c } }
   []
}

fn by_key(int code) str {
   "The card a letter stands for, or an empty string."
   if code<key.KEY_A || code>key.KEY_Z { return "" }
   for c in cards() { if str.ord(to_str(c[3]))==65+code-key.KEY_A { return to_str(c[0]) } }
   ""
}

fn _bodies(any scene) int {
   def sim=is_dict(scene) ? scene.get("physics",0) : 0
   is_dict(sim) ? int(sim.get("debug",0)) : 0
}

fn active(any scene,bool wire) str {
   "The id of the view on screen, or an empty string for the picture."
   if style.view()>0 { return "view:"+to_str(style.VIEWS[style.view()][0]) }
   if passes.active() { return "pass:"+passes.selected_id() }
   if passes.meshlets_on() { return "shade:meshlets" }
   if wire { return "shade:wireframe" }
   if lighting.display>0 && lighting.display<lighting.VIEW_IDS.len { return "shade:"+to_str(lighting.VIEW_IDS[lighting.display]) }
   def int bodies=_bodies(scene)
   bodies==1 ? "phys:colliders" : (bodies==2 ? "phys:bvh" : "")
}

fn choose(str id,any scene,bool wire) list {
   "Switch to a view, or back to the picture for its own id or an empty one. Style views change at once; the engine commands for the rest are returned."
   def str was=active(scene,wire)
   mut list out=[]
   if style.view()>0 { _=style.set_view("") }
   if str.startswith(was,"shade:") || str.startswith(was,"pass:") { out=out.append("shading lit") }
   if _bodies(scene)>0 { out=out.append("physics hide") }
   if id=="" || id==was { return out }
   def int at=str.find(id,":")
   def str kind=str.str_slice(id,0,at),name=str.str_slice(id,at+1,id.len)
   if kind=="view" { _=style.set_view(name) }
   elif kind=="shade" { out=out.append("shading "+name) }
   elif kind=="phys" { out=out.append("physics "+name) }
   elif kind=="pass" { out=out.append("pass "+name) }
   out
}

;; ---- In play ---------------------------------------------------------------
mut int _armed_to=0
mut str _word=""
mut str _more=""
mut int _word_to=0

fn armed() bool { _armed_to>ticks() }

fn showing() bool { armed() || _word_to>ticks() }

fn disarm() { _armed_to=0 }

fn arm() bool {
   "F4: wait for a letter. False when it was waiting already, which asks for the picture."
   def bool twice=armed()
   _armed_to=twice ? 0 : ticks()+6000000000
   _word_to=0
   !twice
}

fn said(str id) {
   "Name the view that just came on."
   _armed_to=0
   def list c=card_for(id)
   _word=c.len>0 ? to_str(c[2]) : "Picture"
   _more=c.len>0 ? to_str(c[4]) : ""
   _word_to=ticks()+2600000000
}

fn overlay(any font,f64 width,f64 height) bool {
   "The list of keys while F4 waits, then the name of the view. True while something shows."
   def int now=ticks(),face=int(font)
   def bool list_on=_armed_to>now
   if (!list_on && _word_to<=now) || width<200.0 { return false }
   def int ink=gui.theme_color_u32("text"),dim=gui.theme_color_u32("text_dim"),accent=gui.theme_color_u32("accent")
   def f64 text=gfx.font_line_height(face),u=text/18.0
   mut list runs=[]
   if !list_on {
      mut f64 w=float(gfx.measure_text_plain(face,_word))
      def f64 more=float(gfx.measure_text_plain(face,_more))
      if more>w { w=more }
      w=w+28.0*u
      if w>width-16.0 { w=width-16.0 }
      def f64 h=(_more=="" ? 1.0 : 2.0)*text+16.0*u,x=(width-w)*0.5,y=height*0.10
      _plate(x,y,w,h,u)
      runs=[_word,x+14.0*u,y+8.0*u,accent]
      if _more!="" { runs=runs.append(_more).append(x+14.0*u).append(y+8.0*u+text).append(ink) }
   } else {
      def list all=cards()
      mut f64 cell=0.0
      for c in all { cell=max(cell,float(gfx.measure_text_plain(face,to_str(c[2])))) }
      cell+=40.0*u
      mut int cols=int((width-40.0*u)/cell)
      if cols>4 { cols=4 }
      if cols<1 { cols=1 }
      def int deep=(all.len+cols-1)/cols
      def f64 w=float(cols)*cell+20.0*u,h=float(deep+1)*(text+4.0*u)+24.0*u,x=(width-w)*0.5,y=height*0.08
      _plate(x,y,w,h,u)
      runs=["Debug views",x+14.0*u,y+9.0*u,accent,"F4  picture",x+w-14.0*u-float(gfx.measure_text_plain(face,"F4  picture")),y+9.0*u,dim]
      for i in range(all.len) {
         def int col=i/deep,line=i%deep+1
         def f64 cx=x+14.0*u+float(col)*cell,cy=y+16.0*u+float(line)*(text+4.0*u)
         runs=runs.append(to_str(all[i][3])).append(cx).append(cy).append(accent)
         runs=runs.append(to_str(all[i][2])).append(cx+20.0*u).append(cy).append(ink)
      }
   }
   _=gfx.draw_text_runs_flat_colors(face,runs)
   true
}

fn _plate(f64 x,f64 y,f64 w,f64 h,f64 u) {
   gfx.draw_rect_rounded_sdf(x-1.0,y-1.0,w+2.0,h+2.0,8.0*u,gui.theme_color_u32("border"))
   gfx.draw_rect_rounded_sdf(x,y,w,h,8.0*u,gui.theme_color_u32("popup",0.94))
}

;; ---- Time ------------------------------------------------------------------
;; Zero would divide by the length of a frame in the walker, so a stopped
;; world still creeps: one tick in five minutes.
def f64 _STILL=0.0002
mut f64 _speed=1.0
mut int _steps=0
mut bool _held_time=false

fn speed() f64 { _speed }

fn set_speed(f64 rate) { _speed=rate<0.0 ? 0.0 : (rate>4.0 ? 4.0 : rate) _held_time=true }

fn step_time(int frames=1) { set_speed(0.0) _steps=frames }

fn tick(any scene) {
   "Once a frame: hand the chosen pace to the bodies, the player and the sky."
   if !_held_time { return }
   def f64 now=_steps>0 ? 1.0 : (_speed<=0.0 ? _STILL : _speed)
   if _steps>0 { _steps-=1 }
   weather.run(_speed<=0.0 && _steps==0 ? 0.0 : now)
   def sim=is_dict(scene) ? scene.get("physics",0) : 0
   if is_dict(sim) {
      sim["time_scale"]=now
      def drill=sim.get("drill",0)
      if is_dict(drill) { drill["time_scale"]=now }
   }
   ;; At full speed the switches of the halls own the pace again.
   if _speed==1.0 && _steps==0 { _held_time=false }
}

;; ---- The page --------------------------------------------------------------
fn _mix(f64 r,f64 g,f64 b) int { gui.pack_rgba(r,g,b,1.0) }

fn _wheel(f64 t) int {
   ;; A soft rainbow for tiles.
   _mix(0.56+0.40*cos(6.2832*t),0.56+0.40*cos(6.2832*(t-0.33)),0.60+0.38*cos(6.2832*(t-0.67)))
}

fn _tile(str id,f64 x,f64 y,f64 e) {
   ;; A sketch of what the view paints, drawn on an 8 by 8 raster.
   def f64 u=e/8.0
   gui.paint_rect(x,y,e,e,_mix(0.07,0.08,0.11))
   def str name=str.str_slice(id,str.find(id,":")+1,id.len)
   if name=="gauge" || name=="height" {
      ;; Bands over the depth, or closed lines around a hill.
      for i in range(4) {
         if name=="gauge" { gui.paint_rect(x,y+2.0*float(i)*u,e,1.6*u,_wheel(0.55+0.11*float(i))) }
         else {
            def f64 q=float(i)*u
            _ring(x+q,y+q,e-2.0*q,i%2==0 ? 0.5*u : 0.25*u,_wheel(0.28+0.08*float(i)))
         }
      }
   } elif name=="facing" || name=="normals" {
      for j in range(4) { for i in range(4) { gui.paint_rect(x+2.0*float(i)*u,y+2.0*float(j)*u,1.7*u,1.7*u,_mix(0.2+0.25*float(i),0.9-0.2*float(j),0.95-0.1*float(i))) } }
   } elif name=="levels" {
      for i in range(4) { def f64 q=float(i)*u gui.paint_rect(x+q,y+q,e-2.0*q,e-2.0*q,_wheel(0.75-0.25*float(i))) }
   } elif name=="split" {
      for i in range(4) { gui.paint_rect(x+(i%2==0 ? 0.0 : 4.2*u),y+(i<2 ? 0.0 : 4.2*u),3.8*u,3.8*u,_wheel(0.22*float(i)+0.08)) }
   } elif name=="light" || name=="ao" || name=="mr" || name=="gi" || name=="daylight" {
      ;; One value from low to high.
      for i in range(8) {
         def f64 t=float(i)/7.0
         gui.paint_rect(x+float(i)*u,y,u+0.5,e,name=="light" ? _mix(t,0.85-abs(t-0.5)*1.5,1.0-t) : (name=="mr" ? _mix(0.2,1.0-0.8*t,0.2+0.75*t) :
               (name=="gi" ? _mix(0.15+0.8*t,0.12+0.55*t,0.10+0.25*t) : _mix(0.1+0.88*t,0.1+0.88*t,0.12+0.88*t))))
      }
   } elif name=="edges" || name=="wireframe" || name=="bvh" || name=="colliders" {
      if name=="wireframe" {
         for i in range(3) {
            def f64 q=e*float(i)*0.5
            _=gui.paint_line(x,y+q,x+e,y+q,_mix(0.55,0.75,1.0),1.0)
            _=gui.paint_line(x+q,y,x+q,y+e,_mix(0.55,0.75,1.0),1.0)
         }
         _=gui.paint_line(x,y,x+e,y+e,_mix(0.35,0.5,0.75),1.0)
      } else {
         _ring(x+0.8*u,y+0.8*u,e-1.6*u,0.45*u,name=="edges" ? _mix(0.95,0.95,0.95) : _mix(0.95,0.62,0.22))
         _ring(x+3.2*u,y+3.6*u,3.2*u,0.45*u,name=="colliders" ? _mix(0.35,0.9,0.5) : _mix(0.7,0.7,0.75))
         if name=="bvh" { _ring(x+1.6*u,y+1.6*u,2.2*u,0.4*u,_mix(0.4,0.7,1.0)) }
      }
   } else {
      ;; Coloured cells: grids, chunks, kinds, clusters and what comes later.
      def int cells=name=="chunks" || name=="grid" ? 4 : 5
      def f64 c=e/float(cells)
      mut int s=17
      for i in range(name.len) { s=(s*31+str.byte_at(name,i))%9973 }
      for j in range(cells) { for i in range(cells) {
            s=(s*137+29)%9973
            if name=="clip" { gui.paint_rect(x+float(i)*c,y+float(j)*c,c-1.0,c-1.0,s%5==0 ? _mix(0.95,0.2,0.2) : (s%7==0 ? _mix(0.2,0.4,1.0) : _mix(0.38,0.38,0.4))) }
            elif name=="detail" { gui.paint_rect(x+float(i)*c,y+float(j)*c,c-1.0,c-1.0,_mix(0.12+0.0008*float(s%1000),0.1,0.25+0.0005*float(s%1000))) }
            else { gui.paint_rect(x+float(i)*c,y+float(j)*c,c-1.0,c-1.0,_wheel(float(s%100)*0.01)) }
         } }
   }
}

fn _ring(f64 x,f64 y,f64 e,f64 t0,int ink) {
   def f64 t=t0<1.0 ? 1.0 : t0
   gui.paint_rect(x,y,e,t,ink) gui.paint_rect(x,y+e-t,e,t,ink)
   gui.paint_rect(x,y,t,e,ink) gui.paint_rect(x+e-t,y,t,e,ink)
}

fn _card(list c,bool on) bool {
   def str id=to_str(c[0]),letter=to_str(c[3])
   def f64 z=gui.scale(),line=gui._font_h_for(gui._font_small_id()),head=gui.text_line_height()
   def f64 h=head+2.0*line+10.0*z
   def list rect=gui._layout_rect(gui.remaining_w(),h)
   def f64 x=float(rect[0]),y=float(rect[1]),w=float(rect[2]),rh=float(rect[3])
   def str full=gui._wid("card_"+id)
   gui._register_focusable(full)
   gui._begin_interact_widget(full,x,y,w,rh,true)
   def bool over=gui._iw_hovered,held=gui._iw_held
   def bool clicked=gui._iw_clicked || gui._widget_key_activate(full) || gui._a11y_found(full,"activate")
   gui._accessibility_record(full,"button",to_str(c[2]),letter,rect,on,on)
   if !gui._iw_visible { return clicked }
   def int ink=gui.theme_color_u32("text"),dim=gui.theme_color_u32(on ? "text" : "text_dim")
   gui._field(x,y,w,rh,on ? gui.theme_color_u32("accent") : gui.theme_color_u32("border"),
      gui.theme_color_u32(held || over ? "surface_hover" : "surface"),5.0*z,gui._kbd_focus_id==full)
   if on { gui.paint_rounded_rect(x+1.0,y+1.0,w-2.0,rh-2.0,4.0*z,gui.theme_color_u32("accent",0.30)) }
   def f64 edge=rh-14.0*z,tx=x+edge+16.0*z,room=x+w-tx-6.0*z
   _tile(id,floor(x+7.0*z),floor(y+7.0*z),floor(edge))
   def str name=str.str_slice(id,str.find(id,":")+1,id.len)
   def f64 art=15.0*z
   gui._draw_control_icon(icons.icon_sprite(_ART.contains(name) ? to_str(_ART[name]) : "eye"),tx,y+5.0*z+(head-art)*0.5,art,1.0,on)
   def f64 cap=letter=="" ? 0.0 : gui._text_fit_width(gui._font_small_id(),letter)+9.0*z
   gui._draw_text_ui_clipped(to_str(c[2]),tx+art+5.0*z,y+5.0*z,ink,room-art-cap-9.0*z,rect)
   if cap>0.0 {
      def f64 kx=x+w-cap-5.0*z
      gui.paint_rounded_rect(kx,y+5.0*z,cap,line+2.0*z,3.0*z,gui.theme_color_u32("surface_active"))
      gui._draw_text_ui_small_clipped(letter,kx+4.5*z,y+6.0*z,ink,cap,rect)
   }
   def list words=tweak.wrapped(to_str(c[4]),room,2)
   for i in range(words.len) { gui._draw_text_ui_small_clipped(to_str(words[i]),tx,y+5.0*z+head+float(i)*line,dim,room+4.0*z,rect) }
   _=gui.tooltip(to_str(c[2])+": "+to_str(c[4]))
   clicked
}

fn _meter(str label,str value,f64 share) {
   ;; Name, number, and how full it is; red past nine tenths.
   def f64 z=gui.scale(),line=gui._font_h_for(gui._font_small_id())
   def list r=gui._layout_rect(gui.remaining_w(),line+(share>=0.0 ? 7.0 : 2.0)*z)
   if !gui._current_clip_intersects(r) { return }
   def f64 x=float(r[0]),y=float(r[1]),w=float(r[2]),vw=gui._text_fit_width(gui._font_small_id(),value)
   gui._draw_text_ui_small_clipped(label,x,y,gui.theme_color_u32("text_dim"),w-vw-10.0*z,r)
   gui._draw_text_ui_small_clipped(value,x+w-vw-2.0*z,y,gui.theme_color_u32("text"),vw+2.0*z,r)
   if share>=0.0 {
      def f64 part=share>1.0 ? 1.0 : share
      gui.paint_rect(x,y+line+1.0*z,w,2.0*z,gui.theme_color_u32("surface_active"))
      gui.paint_rect(x,y+line+1.0*z,w*part,2.0*z,gui.theme_color_u32(part>0.9 ? "danger" : "accent"))
   }
}

fn _ms(f64 v) str {
   def int q=int(floor(v*100.0+0.5))
   to_str(q/100)+"."+(q%100<10 ? "0" : "")+to_str(q%100)+" ms"
}

fn _many(int n) str {
   if n>=1000000 { return to_str(n/1000000)+"."+to_str(n/100000%10)+" M" }
   n>=10000 ? to_str(n/1000)+" k" : to_str(n)
}

fn _meters(dict st) {
   def rs=st.get("renderer",{})
   def f64 frame=float(st.get("last_frame_ms",0.0)),gpu=float(rs.get("gpu_ms",0.0))
   _meter("Frame",_ms(frame),frame/16.7)
   _meter("World, processor",_ms(float(st.get("last_world_ms",0.0))),float(st.get("last_world_ms",0.0))/16.7)
   _meter("Graphics card",gpu>0.0 ? _ms(gpu) : "not measured",gpu>0.0 ? gpu/16.7 : -1.0)
   _meter("Triangles",_many(int(rs.get("triangles",0))),-1.0)
   _meter("Draw calls",_many(int(rs.get("draws",0))),-1.0)
   def scene=st.get("scene",0)
   if is_dict(scene) && scene.contains("hybrid_gpu_culled") {
      def int culled=int(scene["hybrid_gpu_culled"]),visible=int(scene.get("hybrid_gpu_visible",0))
      if visible+culled>0 { _meter("Parts culled",_many(culled)+" of "+_many(visible+culled),float(culled)/float(visible+culled)) }
   }
   def int live=int(effects.counts()[0])
   _meter("Particles in use",to_str(live)+" of "+to_str(effects.MAX_PARTICLES),float(live)/float(effects.MAX_PARTICLES))
   def int resident=int(__heap_collect(20))/1024,mapped=int(__heap_collect(25))/1024
   _meter("Memory",to_str(mapped>=512 ? resident-mapped : resident)+" MB",-1.0)
   def list land=terrain.stats()
   if int(land[1])>0 {
      _meter("Land ready",to_str(land[0])+" of "+to_str(land[1])+" chunks",float(land[0])/float(land[1]))
      _meter("Land triangles",_many(int(land[2])),-1.0)
      def list cache=terrain.cache_stats()
      if int(cache[1])>0 { _meter("Brick store",to_str(int(cache[0])/1048576)+" of "+to_str(int(cache[1])/1048576)+" MB",float(cache[0])/float(cache[1])) }
      _meter("Bricks reused",_many(int(cache[2]))+" of "+_many(int(cache[2])+int(cache[3])),-1.0)
   }
}

fn _time() {
   def list rates=[0.0,0.1,0.25,0.5,1.0,2.0]
   mut int now= -1
   for i in range(rates.len) { if abs(float(rates[i])-_speed)<0.001 { now=i } }
   def int pick=tweak.button_row("debug_speed",["Stop","1/10","1/4","1/2","Normal","Double"],now,44.0)
   if pick>=0 { set_speed(float(rates[pick])) }
   if gui.button("debug_step","One step",gui.remaining_w(),24.0*gui.scale()) { step_time(2) }
   _=gui.tooltip("Stop the world and let it move by one tick.")
   if int(terrain.stats()[1])>0 {
      def bool keep=gui.checkbox("debug_freeze","Keep the land that is loaded",terrain.frozen())
      _=gui.tooltip("Stop streaming: fly on and see where the loaded land ends.")
      if keep!=terrain.frozen() { terrain.freeze(keep) }
   }
}

fn draw(dict st) {
   "The page. A chosen view leaves in st.debug_view for the runtime to apply."
   def scene=st.get("scene",0)
   def str on=active(scene,bool(st.get("wire",false)))
   def bool blocks=int(terrain.stats()[1])>0
   tweak.note("How the engine sees all this. The letter works while this page has the focus; in play press F4 first.")
   if on!="" && gui.button("debug_back","Back to the picture",gui.remaining_w(),26.0*gui.scale()) { st["debug_view"]="" }
   for group in [_ALL,_LAND,_SKIN,_BODY] {
      if !tweak.heading("debug_"+to_str(group),to_str(group),group!=_LAND || blocks) { continue }
      if group==_LAND && !blocks { gui.text_colored("Nothing to see here: visit the Quarry","text_dim") }
      for c in cards() { if to_str(c[1])==group && _card(c,to_str(c[0])==on) { st["debug_view"]=to_str(c[0]) } }
   }
   if tweak.heading("debug_targets","Render targets",false) {
      mut int shown=0
      for row in passes.catalog() {
         if !row.get("target",false) || !row.get("available",false) { continue }
         shown+=1
         def str id="pass:"+to_str(row.get("id"))
         if _card([id,"",to_str(row.get("label")),"",to_str(row.get("description"))],id==on) { st["debug_view"]=id }
      }
      if shown==0 { gui.text_colored("None is drawn this frame","text_dim") }
   }
   if tweak.heading("debug_time","Time") { _time() }
   if tweak.heading("debug_health","How it is doing") { _meters(st) }
}
