;; On-screen instruments and preset watcher. Changes commit at frame
;; boundaries after validation, without touching any rendering state in physics.
module core.os.render.viewer.play.museum.dashboard(initial,shell,preset,presets,choose,adopt,update,hud,keys,vectors,reset,fetched)
use core
use core.common as cmn
use core.math (abs)
use core.math.physics.vehicle as car
use core.math.physics.vehicle_spec as spec
use core.math.physics.bvh (low,high,read_f,write_f)
use core.os.render as gfx
use core.os.render.viewer.engine.world.car.carview as view
use core.os.render.window.input as key
use core.os.render.viewer.graphics.geometry.car as shape
use core.os.render.viewer.play.museum.cartune as tune
use core.os.render.viewer.interface.toolkit.gui as gui
use core.os.render.viewer.engine.world.player.hud as prompts
use core.os.render.viewer.engine.world.player.pad as buttons

mut int _shell=0

fn shell() int { "Bodywork index into the shapes the garage offers." _shell }
mut int _garage_row=0
mut int _paint=0
mut int _rim=0
def list finishes=[["Factory",[]],["Graphite",[0.085,0.10,0.13]],["Alpine",[0.87,0.92,0.96]],["Ocean",[0.02,0.27,0.85]],["Mint",[0.03,0.76,0.49]],["Brass",[0.87,0.52,0.125]],["Ruby",[0.86,0.026,0.09]]]
def list bodies=["Open cage","Rally coupe","Rotary sports","Boxy hatch","Expedition","Rock crawler","Sprint RS","Dune Raid","Trail moto"]
def list modes=["Open","Limited slip","Locked"]

;; Garage rows: [name, slot, least, most, step, what it picks, section]. An
;; empty pick is a slider over its slot; the section shows above its first row.
mut list _offers=[],_bike_offers=[]

fn options() list {
   if _offers.len==0 { _offers=[
         ["Vehicle",0,0,0,0,"car","Look"],["Bodywork",0,0,0,0,"body","Look"],["Paint",0,0,0,0,"paint","Look"],
         ["Wheels",0,0,0,0,"wheels","Look"],["Wheel colour",0,0,0,0,"rim","Look"],
         ["Power",car.TUNE+1,0.7,1.5,0.05,"","Drive"],["Boost",car.SETUP,0.0,1.6,0.1,"","Drive"],
         ["Spool",car.SETUP+1,0.5,2.0,0.1,"","Drive"],["Front drive",spec.FRONT_SHARE,0.0,1.0,0.05,"","Drive"],
         ["Differential",spec.DIFF,0.0,2.0,1.0,"diff","Drive"],["Shifting",car.TUNE+3,0.0,1.0,1.0,"shift","Drive"],
         ["Springs",spec.SPRING,0.65,1.6,0.05,"","Chassis"],["Brakes",car.SETUP+3,0.65,1.5,0.05,"","Chassis"]] }
   if _shell!=8 { return _offers }
   if _bike_offers.len==0 {
      for row in _offers {
         if row[5]!="body" && row[5]!="wheels" { _bike_offers=_bike_offers.append(row) }
      }
   }
   _bike_offers
}

mut int _wheels=0
mut int _preset=0
mut int _row=0
mut int _top=0
mut f64 _check=0.0
mut str _source=""
mut str _label=""
def list names=["rally","coupe","utility","monster","sports","hatch","sprint","raid","moto"]

fn _worn(dict data) int {
   ;; A preset names its shell, or says only whether it is enclosed.
   def look=data.get("exterior",false)
   if !is_str(look) { return look ? 1 : 0 }
   def all=shape.SHELLS()
   for i in range(all.len) { if all[i]==look { return i } }
   0
}

fn _shod(dict data) int {
   def all=shape.WHEELS()
   for i in range(all.len) { if all[i][1]==data.get("wheels","") { return i } }
   0
}

fn preset() int { "Which vehicle is live." _preset }

fn presets() list {
   "Every vehicle on offer: [settings, bodywork, wheels, name]."
   mut list out=[]
   for i in range(names.len) {
      def data=spec.load(_file(i))
      out=out.append([data,_worn(data),_shod(data),to_str(data.get("name",names[i]))])
   }
   out
}

fn _file(int n) str { "etc/assets/models/vehicles/"+to_str(names[n])+".json" }

fn reset() { _paint=0 _rim=0 _garage_row=0 _preset=0 _row=0 _check=0.0 _source="" _label="" }

fn fetched(ptr v) { "The first car stands: read its settings." tune.capture(v,to_str(names[_preset])) }

fn initial() dict {
   reset()
   _preset=cmn.env_int_clamped("NY_RALLY_PRESET",3,0,names.len-1)
   _source=spec.source(_file(_preset))
   def data=spec.parse(_source)
   _shell=_worn(data) _wheels=_shod(data) view.style(_wheels)
   _label=to_str(data.get("name","Rally"))
   data
}

fn _wear(ptr v,int next,str text,bool change) bool {
   def data=spec.parse(text)
   def f64 height=read_f(v,spec.HEIGHT),radius=read_f(v,spec.WHEEL_R)
   if !spec.apply(v,data) { return false }
   _source=text _preset=next _label=to_str(data.get("name",names[next]))
   if car.grounded(v) {
      def f64 d=read_f(v,spec.HEIGHT)-height
      for j in range(3) { write_f(v,j,read_f(v,j)+d*car.axis_y(v,j)) }
   }
   if change {
      _garage_row=0
      _shell=_worn(data) _wheels=_shod(data) view.style(_wheels)
      if view.ready() { view.exterior(_shell) view.mend() }
      car.repair(v)
   }
   ;; Start from the car itself; what the driver changed is put back below.
   write_f(v,car.TUNE,1.0) write_f(v,car.TUNE+1,1.0)
   write_f(v,car.TUNE+2,1.0) write_f(v,car.TUNE+4,0.0) write_f(v,car.TUNE+5,1.0) write_f(v,car.TUNE+6,1.0) write_f(v,car.TUNE+7,car.AIR_CONTROL)
   for i in range(4) { write_f(v,car.SETUP+i,1.0) }
   ;; Retain tyre road speed across a different wheel radius. Rebase all
   ;; spring lengths before taking a derivative in the new suspension.
   for i in range(4) {
      def int w=car.wheel(i)
      write_f(v,w+2,read_f(v,w+2)*radius/read_f(v,spec.WHEEL_R))
      for slot in [0,27,39] { write_f(v,w+slot,read_f(v,spec.REST_LEN)) }
   }
   write_f(v,car.ENG_GEAR,low(read_f(v,spec.GEARS),float(car.gear(v))))
   write_f(v,car.ENG_SHIFT,0.0) write_f(v,car.ENG_NEXT,float(car.gear(v)))
   write_f(v,car.ENG_OMEGA,low(read_f(v,spec.REDLINE),high(read_f(v,spec.IDLE),read_f(v,car.ENG_OMEGA))))
   write_f(v,car.ENG_BOOST,0.0)
   tune.capture(v,to_str(names[next]))
   car.wake(v)
   true
}

fn choose(ptr v,int n) bool {
   "Turn the live car into another preset."
   n==_preset || _wear(v,n,spec.source(_file(n)),true)
}

fn adopt(ptr v,int n) {
   "Another car, ready made, is the live one now."
   _garage_row=0
   _source=spec.source(_file(n)) _preset=n
   def data=spec.parse(_source)
   _label=to_str(data.get("name",names[n])) _shell=_worn(data) _wheels=_shod(data) _paint=0 _rim=0 _check=0.0
   tune.capture(v,to_str(names[n]))
   car.wake(v)
}

fn _group(int row,int way) int {
   ;; The first row of the next section, or of this one and then the one before.
   def rows=tune.ROWS()
   mut int at=row
   if way>0 {
      while at<rows.len && rows[at][6]==rows[row][6] { at+=1 }
      return at<rows.len ? at : 0
   }
   if at==0 { at=rows.len }
   at-=1
   while at>0 && rows[at-1][6]==rows[at][6] { at-=1 }
   at
}

fn update(ptr v,dict state,int k,f64 dt) str {
   if k==key.KEY_H { state["rally_debug"]=!state.get("rally_debug",false) state["garage"]=false }
   if k==key.KEY_U {
      if car.speed(v)>0.8 { return "Stop to open the garage" }
      state["garage"]=!state.get("garage",false) state["rally_debug"]=false
      _garage_row=0
   }
   def bool shop=state.get("garage",false)
   mut int cycle=k==key.KEY_P ? 1 : 0
   tune.tick(dt)
   def bool setup=state.get("rally_debug",false)
   if setup && !shop {
      def int n=tune.ROWS().len
      if k==key.KEY_UP { _row=(_row+n-1)%n }
      if k==key.KEY_DOWN { _row=(_row+1)%n }
      if k==key.KEY_PAGE_DOWN { _row=_group(_row,1) }
      if k==key.KEY_PAGE_UP { _row=_group(_row,-1) }
      if k==key.KEY_LEFT { tune.nudge(v,_row,-1) }
      if k==key.KEY_RIGHT { tune.nudge(v,_row,1) }
      if k==key.KEY_BACKSPACE { tune.back(v,_row) }
      if k==key.KEY_DELETE { tune.back_all(v) return "Every setting is back to the car's own" }
   }
   if shop {
      if k==key.KEY_UP { _garage_row=(_garage_row+options().len-1)%options().len }
      if k==key.KEY_DOWN { _garage_row=(_garage_row+1)%options().len }
      if k==key.KEY_LEFT || k==key.KEY_RIGHT {
         def int way=k==key.KEY_LEFT ? -1 : 1
         def r=options()[_garage_row]
         def str pick=to_str(r[5])
         if pick=="car" { cycle=way }
         elif pick=="body" { def int count=bodies.len-1 _shell=(_shell+way+count)%count view.exterior(_shell) }
         elif pick=="wheels" { _wheels=(_wheels+way+shape.WHEELS().len)%shape.WHEELS().len view.style(_wheels) }
         elif pick=="paint" { _paint=(_paint+way+finishes.len)%finishes.len view.paint(finishes[_paint][1]) }
         elif pick=="rim" { _rim=(_rim+way+finishes.len)%finishes.len view.rims(finishes[_rim][1]) }
         elif pick=="diff" {
            write_f(v,int(r[1]),low(float(r[3]),high(float(r[2]),read_f(v,int(r[1]))+float(way))))
            car.wake(v)
         } else {
            ;; The same settings as the Handling panel, so both agree.
            for i in range(tune.ROWS().len) { if tune.ROWS()[i][1]==r[1] && tune.ROWS()[i][5]!="feel" { tune.nudge(v,i,way) } }
         }
      }
   }
   _check+=dt
   def bool change=cycle!=0
   if !change && _check<0.7 { return "" }
   _check=0.0
   def int next=change ? (_preset+cycle+names.len)%names.len : _preset
   def str text=spec.source(_file(next))
   if !change && text==_source { return "" }
   if !_wear(v,next,text,change) { return "Invalid preset   /   Previous settings retained" }
   shop ? "" : (change ? "Driving   /   " : "Reloaded   /   ")+_label
}

fn _line(list p,list dir,f64 scale,int color) {
   def q=[float(p[0])+scale*float(dir[0]),float(p[1])+scale*float(dir[1]),float(p[2])+scale*float(dir[2])]
   gfx.draw_line(p,q,color,0.025)
}

fn vectors(ptr v,list world) {
   gfx.set_model_matrix(world)
   for i in range(4) {
      def int w=car.wheel(i)
      def f64 sign=i%2==0 ? 1.0 : -1.0
      def f64 x=sign*(i<2 ? read_f(v,spec.TRACK_F) : read_f(v,spec.TRACK_R)),z=i<2 ? read_f(v,spec.BASE_F) : read_f(v,spec.BASE_R)
      mut list start=[],patch=[],normal=[],along=[],up=[]
      for j in range(3) {
         start=start.append(car.world_point(v,x,car.mount(v)+0.3,z,j))
         patch=patch.append(read_f(v,w+9+j)) normal=normal.append(read_f(v,w+12+j))
         along=along.append(read_f(v,w+23+j)) up=up.append(car.axis_y(v,j))
      }
      _line(start,up,-(0.30+read_f(v,spec.TRAVEL)+car.radius(v,i)),0xffee8855)
      if read_f(v,w+8)<0.5 { continue }
      def f64 nx=float(normal[0]),ny=float(normal[1]),nz=float(normal[2]),ax=float(along[0]),ay=float(along[1]),az=float(along[2])
      def side=[ny*az-nz*ay,nz*ax-nx*az,nx*ay-ny*ax]
      _line(patch,normal,0.85,0xff85f4a1)
      _line(patch,along,read_f(v,w+15)/2400.0,0xff47a8ff)
      _line(patch,side,read_f(v,w+16)/2400.0,0xffe270ff)
      _line(patch,up,4.0*(read_f(v,spec.TRAVEL)-read_f(v,w)),0xff66faff)
   }
}

fn _bar(f64 x,f64 y,f64 width,f64 share,int color) {
   gfx.draw_rect(x,y,width,3.0,gui.theme_color_u32("text_dim",0.26))
   if share>0.0 { gfx.draw_rect(x,y,width*low(1.0,share),3.0,color) }
}

fn keys(int font,list pairs,f64 x,f64 y,f64 u) f64 {
   "A row of key hints: each key in the accent, what it does beside it. Returns where the next would start."
   def int accent=gui.theme_color_u32("accent"),dim=gui.theme_color_u32("text_dim")
   mut f64 at=x
   for i in range(int(pairs.len/2)) {
      def str name=to_str(pairs[i*2]),what=to_str(pairs[i*2+1])
      gfx.draw_text(font,name,at,y,accent)
      at+=float(gfx.measure_text_plain(font,name))+6.0*u
      gfx.draw_text(font,what,at,y,dim)
      at+=float(gfx.measure_text_plain(font,what))+14.0*u
   }
   at
}

fn _choice(str pick,f64 value) str {
   if pick=="car" { return _label }
   if pick=="body" { return to_str(bodies[_shell]) }
   if pick=="wheels" { return to_str(shape.WHEELS()[_wheels][0]) }
   if pick=="paint" { return to_str(finishes[_paint][0]) }
   if pick=="rim" { return to_str(finishes[_rim][0]) }
   if pick=="diff" { return to_str(modes[int(value)]) }
   if pick=="shift" { return value>0.5 ? "Automatic" : "Manual" }
   value>0.5 ? "On" : "Off"
}

fn hud(ptr v,dict state,int font,f64 width,f64 height) {
   def bool shop=state.get("garage",false)
   if !shop && !state.get("rally_debug",false) { return }
   def bool pad=state.get("drive_pad",false)
   def int text=gui.theme_color_u32("text"),dim=gui.theme_color_u32("text_dim"),faint=gui.theme_color_u32("text_faint")
   def int accent=gui.theme_color_u32("accent"),back=gui.theme_color_u32("popup",0.97),edge=gui.theme_color_u32("border")
   ;; Everything follows the text size, and closes up on a short window.
   def f64 line=gfx.font_line_height(font)
   def rows=shop ? options() : tune.ROWS()
   def int selected=shop ? _garage_row : _row
   ;; Lay the rows and their section titles out once, then show as many as
   ;; fit, with the chosen one in view.
   mut list lines=[]
   mut str group=""
   mut int chosen=0
   for i in range(rows.len) {
      if to_str(rows[i][6])!=group { group=to_str(rows[i][6]) lines=lines.append(-1-i) }
      if i==selected { chosen=lines.len }
      lines=lines.append(i)
   }
   def f64 u=high(0.75,line/18.0),extra=shop ? 118.0 : 142.0
   def int fit=int(high(6.0,low(float(shop ? lines.len : 20),((height-36.0)/u-extra)/24.0)))
   def int over=lines.len-fit
   if chosen<_top+2 { _top=chosen-2 }
   if chosen>_top+fit-2 { _top=chosen-fit+2 }
   _top=_top>over ? over : _top
   _top=_top<0 || over<=0 ? 0 : _top
   def f64 body=24.0*float(over>0 ? fit : lines.len)
   def f64 x=18.0,y=18.0,w=324.0*u,left=x+16.0*u,right=x+w-16.0*u
   gfx.draw_rect_sharp(x,y,w,(body+extra)*u,back,4.0)
   gfx.draw_text(font,shop ? "Garage" : "Handling",left,y+13.0*u,text)
   if shop { gfx.draw_text(font,to_str(int(read_f(v,spec.MASS)))+" kg",x+100.0*u,y+13.0*u,faint) }
   else { gfx.draw_text(font,_label,x+100.0*u,y+13.0*u,faint) }
   if pad { _=prompts.legend(font,buttons.B,"Close",right-62.0*u,y+13.0*u,u) }
   elif shop { _=keys(font,["U","Drive"],right-62.0*u,y+13.0*u,u) }
   else { _=keys(font,["H","Close"],right-62.0*u,y+13.0*u,u) }
   gfx.draw_rect(left,y+40.0*u,right-left,1.0,edge)
   mut f64 top=y+46.0*u
   for n in range(over>0 ? fit : lines.len) {
      def int i=int(lines[_top+n])
      if i<0 {
         gfx.draw_text(font,rows[-1-i][6],left,top+4.0*u,faint)
         top+=24.0*u
         continue
      }
      def r=rows[i]
      def str pick=to_str(r[5])
      def f64 ty=top+(24.0*u-line)*0.5
      def bool active=i==selected
      def int tone=active ? accent : text
      if active {
         gfx.draw_rect(x+6.0*u,top,w-12.0*u,24.0*u,gui.theme_color_u32("accent",0.14))
         gfx.draw_rect(x+6.0*u,top,2.0,24.0*u,accent)
      }
      gfx.draw_text(font,r[0],left,ty,tone)
      if shop && pick.len>0 {
         ;; Arrows on the chosen row show that Left and Right change it.
         if active {
            gfx.draw_text(font,"<",x+132.0*u,ty,accent)
            gfx.draw_text(font,">",right-8.0*u,ty,accent)
         }
         def int index=pick=="paint" ? _paint : (pick=="rim" ? _rim : 0)
         if index>0 { gfx.draw_circle(right-22.0*u,top+12.0*u,5.0*u,finishes[index][1].append(1.0),16) }
         gfx.draw_text(font,_choice(pick,int(r[1])>0 ? read_f(v,int(r[1])) : 0.0),x+150.0*u,ty,tone)
         top+=24.0*u
         continue
      }
      mut int at=i
      if shop { for k in range(tune.ROWS().len) { if tune.ROWS()[k][1]==r[1] && tune.ROWS()[k][5]!="feel" { at=k } } }
      def str amount=tune.shown(v,at)
      if tune.ROWS()[at][5]!="on" {
         def f64 share=tune.share(v,at)
         _bar(x+168.0*u,top+11.0*u,78.0*u,share,active ? accent : dim)
         if active { gfx.draw_circle(x+(168.0+78.0*share)*u,top+12.5*u,4.0*u,accent,12) }
      }
      ;; A dot marks a setting moved from the car's own.
      if tune.changed(v,at) { gfx.draw_circle(x+158.0*u,top+12.5*u,2.5*u,accent,10) }
      gfx.draw_text(font,amount,right-float(gfx.measure_text_plain(font,amount)),ty,amount=="Off" ? faint : tone)
      top+=24.0*u
   }
   if over>0 {
      def f64 track=body*u
      gfx.draw_rect(x+w-4.0,y+46.0*u,2.0,track,gui.theme_color_u32("border",0.6))
      gfx.draw_rect(x+w-4.0,y+46.0*u+track*float(_top)/float(lines.len),2.0,track*float(fit)/float(lines.len),accent)
   }
   mut f64 foot=y+(body+58.0)*u
   gfx.draw_rect(left,foot,right-left,1.0,edge)
   if pad {
      gfx.draw_text(font,"D-pad  Select",left,foot+9.0*u,dim)
      _=prompts.legend(font,buttons.A,"Change",x+154.0*u,foot+9.0*u,u)
      def f64 next=prompts.legend(font,buttons.Y,"Next vehicle",left,foot+33.0*u,u)
      _=prompts.legend(font,buttons.R3,"Door",next,foot+33.0*u,u)
   } elif shop {
      _=keys(font,["Up/Down","Select","Left/Right","Change"],left,foot+9.0*u,0.8*u)
      _=keys(font,["P","Next car","O","Door","H","Handling"],left,foot+33.0*u,0.8*u)
   } else {
      _=keys(font,["Up/Down","Select","Left/Right","Change"],left,foot+9.0*u,0.8*u)
      _=keys(font,["PgUp/PgDn","Section"],left,foot+31.0*u,0.8*u)
      _=keys(font,["Backspace","Reset","Delete","Reset all"],left,foot+53.0*u,0.8*u)
      ;; What the chosen setting does, on its own strip under the panel.
      def str about=to_str(rows[selected][7])
      def f64 room=float(gfx.measure_text_plain(font,about))+32.0*u,by=y+(body+extra+8.0)*u
      if by+30.0*u<height {
         gfx.draw_rect_sharp(x,by,room,30.0*u,back,4.0)
         gfx.draw_text(font,about,left,by+(30.0*u-line)*0.5,dim)
      }
   }
   ;; The tyre panel stands beside the settings, clear of the statistics.
   def f64 px=x+w+10.0*u
   if shop || width<px+338.0*u { return }
   gfx.draw_rect_sharp(px,y,320.0*u,372.0*u,back,4.0)
   gfx.draw_text(font,"Tyres",px+16.0*u,y+13.0*u,text)
   gfx.draw_text(font,"Load",px+104.0*u,y+13.0*u,faint)
   gfx.draw_text(font,"Slip",px+160.0*u,y+13.0*u,faint)
   gfx.draw_text(font,"Angle",px+220.0*u,y+13.0*u,faint)
   gfx.draw_rect(px+16.0*u,y+40.0*u,288.0*u,1.0,edge)
   mut list corners=["FL","FR","RL","RR"]
   mut list inputs=["Throttle","Brake","Steer"]
   for i in range(4) {
      def int at=car.wheel(i),id=int(read_f(v,at+29))
      def f64 cy=y+(74.0+float(i)*56.0)*u,cx=px+38.0*u,cap=high(1.0,read_f(v,at+33)),r=20.0*u
      gfx.draw_circle_lines(cx,cy,r,dim,1.0,32)
      if read_f(v,at+8)>0.0 {
         gfx.draw_circle(cx-r*read_f(v,at+16)/(cap*read_f(v,spec.LATERAL)),cy-r*read_f(v,at+15)/cap,3.8*u,accent,12)
      }
      gfx.draw_text(font,corners[i],px+72.0*u,cy-20.0*u,text)
      gfx.draw_text(font,read_f(v,at+8)>0.0 ? to_str(spec.materials[id]) : "in the air",px+104.0*u,cy-20.0*u,dim)
      gfx.draw_text(font,to_str(int(read_f(v,at+1)))+" N",px+72.0*u,cy+2.0*u,text)
      gfx.draw_text(font,to_str(int(100.0*read_f(v,at+5)))+"%",px+160.0*u,cy+2.0*u,text)
      gfx.draw_text(font,to_str(int(57.29578*read_f(v,at+6)))+" deg",px+220.0*u,cy+2.0*u,text)
   }
   gfx.draw_rect(px+16.0*u,y+280.0*u,288.0*u,1.0,edge)
   for i in range(3) {
      def f64 at=y+(288.0+float(i)*25.0)*u
      gfx.draw_text(font,inputs[i],px+16.0*u,at,text)
      _bar(px+100.0*u,at+7.0*u,94.0*u,i==2 ? 0.5+0.5*read_f(v,car.IN) : read_f(v,car.IN+1+i),accent)
   }
   ;; How hard the car leans: sideways, and fore and aft.
   def f64 gx=px+262.0*u,gy=y+324.0*u,reach=30.0
   gfx.draw_circle_lines(gx,gy,reach*u,dim,1.0,40)
   gfx.draw_circle(gx-u*low(reach,high(-reach,read_f(v,car.ENV+8)*2.0)),gy-u*low(reach,high(-reach,read_f(v,car.ENV+9)*2.0)),4.0*u,accent,16)
}
