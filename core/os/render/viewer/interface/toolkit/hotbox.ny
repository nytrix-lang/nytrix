;; Native command registry, context menus and eight-way marking gestures.
;; All state is caller-owned. Dispatch a non-empty ID returned by pointer(),
;; choose(), or keyboard() once; drawing never invokes a command.
module core.os.render.viewer.interface.toolkit.hotbox(create,register_command,register_menu,bind_context,set_enabled,command,open,open_context,cancel,is_open,sector,pointer,choose,keyboard,search,search_results,recent,paint,demo_event,draw_demo)
use core
use core.str as str
use core.math (PI,atan2,cos,sin,sqrt,min,max,clamp)
use core.os.render as gfx
use core.os.render.viewer.interface.toolkit.gui as gui
use core.os.render.window.consts

def MAX_COMMANDS=128
def MAX_MENUS=32
def MAX_DEPTH=3
def MAX_RESULTS=8
def DEAD=12.0
def TURN=40.0
def REVEAL=0.12
def DWELL=0.28

fn create() dict {
   "Creates an independent registry and interaction state. Register commands, menus, then context bindings."
   {"commands":{},"order":[],"menus":{},"contexts":{},"recent":[],
      "open":false,"menu":"","path":[],"cx":0.0,"cy":0.0,"px":0.0,"py":0.0,
      "scale":1.0,"down":false,"moved":false,"hover":-1,"selected":-1,
      "age":0.0,"dwell":0.0,"visible":false,"mode":"pie","query":"","row":0}
}

fn register_command(dict st,str id,str label,str detail="",bool enabled=true,str branch="") bool {
   "Registers a stable ID (max 128). Existing IDs update in place. A nonempty branch names a radial submenu."
   if id=="" || label=="" { return false }
   def commands=st["commands"]
   if !commands.contains(id) {
      if commands.len>=MAX_COMMANDS { return false }
      st["order"]=st["order"].append(id)
   }
   commands[id]={"id":id,"label":label,"detail":detail,"enabled":enabled,"branch":branch}
   true
}

fn command(dict st,str id) dict {
   "Returns the registered descriptor, or an empty dict if absent."
   st["commands"].get(id,{})
}

fn set_enabled(dict st,str id,bool enabled) bool {
   "Updates command availability immediately, including while a menu is open."
   def item=command(st,id)
   if item.len==0 { return false }
   item["enabled"]=enabled
   true
}

fn register_menu(dict st,str id,list slots) bool {
   "Binds up to eight stable command IDs clockwise from North. Empty strings leave gaps. Rejects unknown IDs."
   if id=="" || slots.len==0 || slots.len>8 { return false }
   def menus=st["menus"]
   if !menus.contains(id) && menus.len>=MAX_MENUS { return false }
   mut copied=[]
   for item in slots {
      if !is_str(item) { return false }
      def key=to_str(item)
      if key!="" && command(st,key).len==0 { return false }
      copied=copied.append(key)
   }
   menus[id]=copied
   true
}

fn bind_context(dict st,str context,str menu) bool {
   "Maps a host-defined context (for example viewport, selection or editor) to a registered pie."
   def contexts=st["contexts"]
   if context=="" || !st["menus"].contains(menu) { return false }
   if !contexts.contains(context) && contexts.len>=MAX_MENUS { return false }
   contexts[context]=menu
   true
}

fn is_open(dict st) bool { bool(st["open"]) }

fn cancel(dict st) {
   "Cancels pending input without dispatching a command or changing history."
   st["open"]=false
   st["down"]=false
   st["hover"]=-1
   st["selected"]=-1
   st["path"]=[]
   st["mode"]="pie"
   st["query"]=""
   st["pressed_slot"]=-2
   st["pressed_row"]=-2
}

fn _pivot(dict st,str menu,f64 x,f64 y,bool down) {
   st["menu"]=menu
   st["cx"]=x
   st["cy"]=y
   st["px"]=x
   st["py"]=y
   st["down"]=down
   st["moved"]=false
   st["hover"]=-1
   st["selected"]=-1
   st["age"]=0.0
   st["dwell"]=0.0
   st["visible"]=!down
   st["pressed_slot"]=-2
}

fn open(dict st,str menu,f64 x,f64 y,bool marking=false,f64 scale=1.0) bool {
   "Opens a named menu at the given physical pixel coordinates. marking=true starts a held pointer gesture; false starts click/keyboard mode. The host should acquire input before opening."
   if !st["menus"].contains(menu) { return false }
   cancel(st)
   st["open"]=true
   st["scale"]=clamp(scale,0.25,4.0)
   st["path"]=[menu]
   _pivot(st,menu,x,y,marking)
   true
}

fn open_context(dict st,str context,f64 x,f64 y,bool marking=false,f64 scale=1.0) bool {
   "Opens the pie associated with the caller's current context."
   open(st,to_str(st["contexts"].get(context,"")),x,y,marking,scale)
}

fn sector(f64 dx,f64 dy,f64 dead=DEAD) int {
   "Direction 0..7, clockwise from North in screen coordinates; -1 in the dead zone."
   if dx*dx+dy*dy<=dead*dead { return -1 }
   mut a=atan2(dx,-dy)+PI/8.0
   if a<0.0 { a+=2.0*PI }
   int(a/(PI/4.0))%8
}

fn _slot(dict st,int idx) str {
   def slots=st["menus"].get(st["menu"],[])
   if idx<0 || idx>=slots.len { return "" }
   to_str(slots[idx])
}

fn _allowed(dict st,str id) bool {
   def c=command(st,id)
   c.len>0 && bool(c.get("enabled",false))
}

fn _can_branch(dict st,str id) bool {
   if !_allowed(st,id) { return false }
   def branch=to_str(command(st,id).get("branch",""))
   branch!="" && st["menus"].contains(branch) && st["path"].len<MAX_DEPTH && !st["path"].contains(branch)
}

fn _branch(dict st,str id,f64 x,f64 y,bool down) bool {
   if !_can_branch(st,id) { return false }
   def branch=to_str(command(st,id)["branch"])
   def visible=bool(st["visible"])
   st["path"]=st["path"].append(branch)
   _pivot(st,branch,x,y,down)
   if visible { st["visible"]=true }
   true
}

fn _back(dict st) {
   if st["path"].len>1 {
      def path=st["path"]
      _=path.pop()
      _pivot(st,to_str(path[path.len-1]),float(st["cx"]),float(st["cy"]),false)
   } else { cancel(st) }
}

fn recent(dict st) list {
   "Returns up to eight recently dispatched leaf command IDs, most recent first."
   mut out=[]
   for id in st["recent"] { out=out.append(id) }
   out
}

fn _dispatch(dict st,str id) str {
   if !_allowed(st,id) || command(st,id).get("branch","")!="" { return "" }
   mut history=[id]
   for old in st["recent"] {
      if old!=id && history.len<MAX_RESULTS { history=history.append(old) }
   }
   st["recent"]=history
   cancel(st)
   id
}

fn choose(dict st,int index) str {
   "Chooses a direction in pie mode or a result index in search mode. Disabled/empty slots never dispatch. Branch choices enter a submenu."
   if !is_open(st) { return "" }
   if st["mode"]=="search" {
      def rows=search_results(st,to_str(st["query"]))
      if index>=0 && index<rows.len { return _dispatch(st,to_str(rows[index])) }
      return ""
   }
   def id=_slot(st,index)
   if !_allowed(st,id) { return "" }
   if command(st,id).get("branch","")!="" {
      _branch(st,id,float(st["cx"]),float(st["cy"]),false)
      return ""
   }
   _dispatch(st,id)
}

fn _search_box(dict st,f64 radius) list {
   def z=float(st["scale"])
   def width=max(144.0*z,radius*2.0)
   def rh=24.0*z
   def rows=search_results(st,to_str(st["query"]))
   [float(st["cx"])-width*0.5,float(st["cy"])-rh*float(max(1,rows.len)+1)*0.5,width,rh]
}

fn _search_hit(dict st,f64 x,f64 y,f64 radius) int {
   def b=_search_box(st,radius)
   if x<float(b[0]) || x>=float(b[0])+float(b[2]) || y<float(b[1])+float(b[3]) { return -1 }
   def i=int((y-float(b[1]))/float(b[3]))-1
   i<search_results(st,to_str(st["query"])).len ? i : -1
}

fn _release_direction(dict st,int idx) str {
   st["down"]=false
   st["visible"]=true
   def id=_slot(st,idx)
   if !_allowed(st,id) { cancel(st) return "" }
   if command(st,id).get("branch","")!="" {
      if !_branch(st,id,float(st["cx"]),float(st["cy"]),false) { cancel(st) }
      return ""
   }
   _dispatch(st,id)
}

fn pointer(dict st,str phase,f64 x,f64 y,f64 dt=0.0,f64 radius=124.0) str {
   "Feeds press, move, release or cancel. dt is seconds since the last move/frame; radius is the drawn pie radius in pixels. The held gesture selects by angle beyond the dead zone; click mode is bounded by the visible ring."
   if !is_open(st) { return "" }
   if phase=="cancel" { cancel(st) return "" }
   if phase!="press" && phase!="move" && phase!="release" { return "" }
   if st["mode"]=="search" {
      def i=_search_hit(st,x,y,radius)
      if phase=="move" && i>=0 && (x!=float(st["px"]) || y!=float(st["py"])) { st["row"]=i }
      st["px"]=x
      st["py"]=y
      if phase=="press" { st["pressed_row"]=i }
      if phase=="release" && i==int(st.get("pressed_row",-1)) {
         st["pressed_row"]=-2
         if i>=0 { return choose(st,i) }
         cancel(st)
      }
      return ""
   }
   def z=float(st["scale"])
   def cx=float(st["cx"]),cy=float(st["cy"])
   def dx=x-cx,dy=y-cy
   def distance=sqrt(dx*dx+dy*dy)
   def held=bool(st["down"])
   def idx=sector(dx,dy,held ? DEAD*z : max(DEAD*z,radius*0.24))
   def old=int(st["hover"])
   st["hover"]=(held || distance<=radius) ? idx : -1
   if x!=float(st["px"]) || y!=float(st["py"]) || phase=="press" { st["selected"]=-1 }
   if phase=="press" && !held {
      st["pressed_slot"]=st["hover"]
      st["px"]=x
      st["py"]=y
      return ""
   }
   if !held {
      st["px"]=x
      st["py"]=y
      if phase=="release" && st["hover"]==st.get("pressed_slot",-2) {
         st["pressed_slot"]=-2
         if int(st["hover"])<0 {
            if distance<=max(DEAD*z,radius*0.24) { _back(st) }
            else { cancel(st) }
            return ""
         }
         return choose(st,int(st["hover"]))
      }
      return ""
   }
   def age=float(st["age"])+max(0.0,dt)
   st["age"]=age
   if age>=REVEAL { st["visible"]=true }
   if idx>=0 { st["moved"]=true }
   if idx>=0 && old==idx { st["dwell"]=float(st["dwell"])+max(0.0,dt) }
   else { st["dwell"]=0.0 }
   ;; A bend after a sufficiently long first segment can enter a nested pie
   ;; immediately. Dwell offers a predictable alternative to the turn.
   def px=float(st["px"]),py=float(st["py"])
   def ax=px-cx,ay=py-cy
   def bx=x-px,by=y-py
   def aa=sqrt(ax*ax+ay*ay),bb=sqrt(bx*bx+by*by)
   if old>=0 && aa>=TURN*z && bb>=DEAD*z && (ax*bx+ay*by)<0.64*aa*bb && (ax*bx+ay*by)>-0.85*aa*bb {
      if _branch(st,_slot(st,old),px,py,true) {
         st["hover"]=sector(bx,by,DEAD*z)
         st["moved"]=true
         st["px"]=x
         st["py"]=y
         if phase!="release" { return "" }
         return _release_direction(st,int(st["hover"]))
      }
   }
   st["px"]=x
   st["py"]=y
   if phase!="release" {
      if idx>=0 && float(st["dwell"])>=DWELL && _branch(st,_slot(st,idx),x,y,true) { return "" }
      return ""
   }
   st["down"]=false
   st["visible"]=true
   if idx<0 {
      ;; A short unmoved click leaves the menu open; a return into the
      ;; dead zone after a stroke or a stationary long hold cancels.
      if st["moved"] || age>0.20 { cancel(st) }
      return ""
   }
   _release_direction(st,idx)
}

fn search(dict st,str query="") bool {
   "Switches the open hotbox to command search. Empty query displays recent commands, then available registered leaves."
   if !is_open(st) || query.len>128 { return false }
   st["mode"]="search"
   st["query"]=query
   st["row"]=0
   st["pressed_row"]=-1
   st["down"]=false
   st["visible"]=true
   true
}

fn search_results(dict st,str query="") list {
   "Returns at most eight stable leaf IDs. Case-insensitive label prefix wins over substring matches in label, ID or detail; recency breaks ties."
   def q=str.lower(query)
   mut order=recent(st)
   for id in st["order"] { if !order.contains(id) { order=order.append(id) } }
   mut out=[]
   for tier in range(2) {
      for id in order {
         def c=command(st,to_str(id))
         if c.len==0 || c.get("branch","")!="" || out.contains(id) { continue }
         def label=str.lower(c["label"])
         def prefix=q=="" || str.startswith(label,q)
         def matched=prefix || str.find(label,q)>=0 || str.find(str.lower(id),q)>=0 || str.find(str.lower(c["detail"]),q)>=0
         if (tier==0 && prefix) || (tier==1 && matched) {
            out=out.append(id)
            if out.len>=MAX_RESULTS { return out }
         }
      }
   }
   out
}

fn keyboard(dict st,int key,str text="") str {
   "Handles navigation for an already-open hotbox. Pass committed text separately (no global text-event interception). 1-8 choose compass slots, arrows navigate, Enter chooses, slash searches, Escape cancels or backs out."
   if !is_open(st) { return "" }
   if key==KEY_ESCAPE {
      if st["mode"]=="search" { st["mode"]="pie" st["query"]="" return "" }
      _back(st)
      return ""
   }
   if st["mode"]=="search" {
      def q=to_str(st["query"])
      if key==KEY_BACKSPACE && q.len>0 {
         mut i=q.len-1
         while i>0 && (load8(q,i)&0xc0)==0x80 { i-=1 }
         search(st,str.str_slice(q,0,i))
      } elif text!="" && q.len+text.len<=128 { search(st,q+text) }
      def rows=search_results(st,to_str(st["query"]))
      if key==KEY_UP { st["row"]=max(0,int(st["row"])-1) }
      if key==KEY_DOWN { st["row"]=min(max(0,rows.len-1),int(st["row"])+1) }
      if key==KEY_ENTER || key==KEY_KP_ENTER { return choose(st,int(st["row"])) }
      return ""
   }
   if key>=KEY_1 && key<=KEY_8 { return choose(st,key-KEY_1) }
   if key==KEY_SLASH { search(st) return "" }
   if text!="" { search(st,text) return "" }
   if key==KEY_UP { st["selected"]=0 }
   elif key==KEY_RIGHT { st["selected"]=2 }
   elif key==KEY_DOWN { st["selected"]=4 }
   elif key==KEY_LEFT { st["selected"]=6 }
   elif key==KEY_TAB { st["selected"]=(int(st["selected"])+1)%8 }
   elif key==KEY_ENTER || key==KEY_KP_ENTER {
      def sel=int(st["selected"])
      return choose(st,sel>=0 ? sel : int(st["hover"]))
   }
   ""
}

;; Ordered GUI geometry. Every sector is a true annular wedge, rather than
;; a rectangular button placed over a decorative circle.
fn _ring(list mesh,f64 cx,f64 cy,f64 inner,f64 outer,f64 start,f64 end,int ink,int steps) list {
   mut out=mesh
   mut i=0
   while i<steps {
      def a=start+(end-start)*float(i)/float(steps)
      def b=start+(end-start)*float(i+1)/float(steps)
      def x0=sin(a),y0=-cos(a),x1=sin(b),y1=-cos(b)
      def ax=cx+x0*inner,ay=cy+y0*inner
      def bx=cx+x0*outer,by=cy+y0*outer
      def dx=cx+x1*inner,dy=cy+y1*inner
      def ex=cx+x1*outer,ey=cy+y1*outer
      out=out.extend([ax,ay,ink,bx,by,ink,ex,ey,ink,ax,ay,ink,ex,ey,ink,dx,dy,ink])
      i+=1
   }
   out
}

fn _center_text(str s,f64 x,f64 y,f64 width,int ink,f64 z) {
   gui.paint_centered_text([x-width*0.5,y,width,15.0*z],s,ink,true)
}

fn _paint_search(dict st,f64 radius) {
   def z=float(st["scale"])
   def b=_search_box(st,radius)
   def x=float(b[0]),y=float(b[1]),w=float(b[2]),h=float(b[3])
   def rows=search_results(st,to_str(st["query"]))
   def surface=gui.theme_color_u32("popup"),edge=gui.theme_color_u32("border")
   def fg=gui.theme_color_u32("text"),dim=gui.theme_color_u32("text_dim")
   def height=h*float(max(1,rows.len)+1)
   gui.paint_rounded_rect(x-1.0,y-1.0,w+2.0,height+2.0,6.0*z,edge)
   gui.paint_rounded_rect(x,y,w,height,5.0*z,surface)
   gui.push_clip_rect(x,y,w,height)
   def q=to_str(st["query"])
   gui.paint_text(x+10.0*z,y+4.0*z,q=="" ? "Search / Recent commands" : "> "+q,q=="" ? dim : fg)
   gui.paint_line(x,y+h,x+w,y+h,edge,1.0)
   if rows.len==0 { gui.paint_text(x+10.0*z,y+h+4.0*z,"No matching commands",dim) }
   mut i=0
   for id in rows {
      def item=command(st,to_str(id))
      def yy=y+h*float(i+1)
      if i==int(st["row"]) { gui.paint_rect(x+1.0,yy,w-2.0,h,gui.theme_color_u32("surface_active")) }
      def enabled=bool(item["enabled"])
      gui.paint_text(x+10.0*z,yy+4.0*z,item["label"],enabled ? fg : gui.theme_color_u32("text_faint"))
      if !enabled { gui.paint_text(x+w-56.0*z,yy+4.0*z,"Disabled",dim,true) }
      i+=1
   }
   gui.pop_clip_rect()
}

fn paint(dict st,f64 radius=124.0) bool {
   "Paints the hotbox in the current ordered GUI layer and clip. The caller owns z-order, scope and input capture. Match radius to pointer()."
   if !is_open(st) || !gui.enabled() { return false }
   if st["mode"]=="search" { _paint_search(st,radius) return true }
   def cx=float(st["cx"]),cy=float(st["cy"]),z=float(st["scale"])
   def accent=gui.theme_color_u32("accent"),fg=gui.theme_color_u32("text")
   def edge=gui.theme_color_u32("border"),muted=gui.theme_color_u32("text_dim")
   if !st["visible"] {
      ;; A fast marking stroke need not wait for the full menu to appear.
      gui.paint_line(cx,cy,float(st["px"]),float(st["py"]),accent,max(1.0,1.5*z))
      return true
   }
   def r=max(32.0*z,radius)
   def inner=max(DEAD*z,r*0.24)
   mut mesh=_ring([],cx,cy,0.0,r+1.0,0.0,PI*2.0,edge,64)
   mesh=_ring(mesh,cx,cy,0.0,inner-1.0,0.0,PI*2.0,gui.theme_color_u32("popup"),32)
   def selection=int(st["selected"])
   def hot=selection>=0 ? selection : int(st["hover"])
   mut i=0
   while i<8 {
      def a=float(i)*PI/4.0
      def id=_slot(st,i)
      def enabled=_allowed(st,id)
      def fill=enabled && i==hot ? gui.theme_color_u32("surface_active") : gui.theme_color_u32(enabled ? "surface" : "window")
      mesh=_ring(mesh,cx,cy,inner,r,a-PI/8.0+0.009,a+PI/8.0-0.009,fill,8)
      if enabled && i==hot { mesh=_ring(mesh,cx,cy,r-3.0*z,r,a-PI/8.0+0.02,a+PI/8.0-0.02,accent,8) }
      i+=1
   }
   gui.paint_triangles(mesh)
   i=0
   while i<8 {
      def id=_slot(st,i)
      def c=command(st,id)
      if c.len>0 {
         def a=float(i)*PI/4.0
         def tx=cx+sin(a)*r*0.68,ty=cy-cos(a)*r*0.68
         def enabled=bool(c["enabled"])
         def ink=enabled ? fg : gui.theme_color_u32("text_faint")
         def label=to_str(c["label"])+(c["branch"]!="" ? " ›" : "")
         _center_text(label,tx,ty-6.0*z,r*0.66,ink,z)
         _center_text(to_str(i+1),tx,ty+8.0*z,r*0.55,i==hot && enabled ? accent : muted,z)
      }
      i+=1
   }
   _center_text(st["path"].len>1 ? "Back" : "Cancel",cx,cy-5.0*z,inner*1.9,muted,z)
   if st["down"] { gui.paint_line(cx,cy,float(st["px"]),float(st["py"]),accent,max(1.0,1.4*z)) }
   true
}

fn _demo_registry() dict {
   def h=create()
   _=register_command(h,"move","Move","Move the object horizontally")
   _=register_command(h,"larger","Grow","Increase object size")
   _=register_command(h,"color","Color","Switch object color")
   _=register_command(h,"clone","Clone","Create another object")
   _=register_command(h,"reset","Reset","Reset object position and size")
   _=register_command(h,"smaller","Shrink","Decrease object size")
   _=register_command(h,"remove","Remove","Delete one object",false)
   _=register_command(h,"shape","Shape","Choose object shape",true,"shapes")
   _=register_command(h,"square","Square","Use square objects")
   _=register_command(h,"circle","Circle","Use round objects")
   _=register_command(h,"diamond","Diamond","Use diamond objects")
   _=register_command(h,"grid","Grid","Toggle preview grid")
   _=register_command(h,"center","Center","Center the objects")
   _=register_command(h,"hide","Hide","Toggle object visibility")
   _=register_menu(h,"model",["move","larger","shape","clone","reset","smaller","remove","color"])
   _=register_menu(h,"shapes",["square","","circle","","diamond","","",""])
   _=register_menu(h,"view",["grid","","center","","hide","","reset",""])
   _=bind_context(h,"Model","model")
   _=bind_context(h,"View","view")
   h
}

fn _demo_action(dict st,str id) {
   if id=="" { return }
   st["hotbox_last"]=id
   st["hotbox_count"]=int(st.get("hotbox_count",0))+1
   if id=="move" { st["hotbox_offset"]=float(st.get("hotbox_offset",0.0))+20.0 }
   elif id=="center" { st["hotbox_offset"]=0.0 }
   elif id=="larger" { st["hotbox_size"]=min(2.0,float(st.get("hotbox_size",1.0))+0.2) }
   elif id=="smaller" { st["hotbox_size"]=max(0.45,float(st.get("hotbox_size",1.0))-0.2) }
   elif id=="clone" { st["hotbox_objects"]=min(5,int(st.get("hotbox_objects",1))+1) }
   elif id=="remove" { st["hotbox_objects"]=max(1,int(st.get("hotbox_objects",1))-1) }
   elif id=="color" { st["hotbox_color"]=!st.get("hotbox_color",false) }
   elif id=="square" || id=="circle" || id=="diamond" { st["hotbox_shape"]=id }
   elif id=="grid" { st["hotbox_grid"]=!st.get("hotbox_grid",true) }
   elif id=="hide" { st["hotbox_hidden"]=!st.get("hotbox_hidden",false) }
   elif id=="reset" {
      st["hotbox_offset"]=0.0
      st["hotbox_size"]=1.0
      st["hotbox_objects"]=1
      st["hotbox_shape"]="square"
      st["hotbox_hidden"]=false
      st["hotbox_color"]=false
   }
}

fn _demo_objects(dict st,list r,f64 z) {
   if st.get("hotbox_hidden",false) { return }
   def count=int(st.get("hotbox_objects",1))
   def size=23.0*z*float(st.get("hotbox_size",1.0))
   def shape=to_str(st.get("hotbox_shape","square"))
   def ink=gui.theme_color_u32(st.get("hotbox_color",false) ? "ok" : "accent")
   def cy=float(r[1])+float(r[3])*0.5
   def span=max(0.0,float(r[2])*0.5-float(count)*size-10.0*z)
   def cx=float(r[0])+float(r[2])*0.5+clamp(float(st.get("hotbox_offset",0.0))*z,-span,span)
   mut i=0
   while i<count {
      def x=cx+(float(i)-float(count-1)*0.5)*(size*2.0+5.0*z)
      if shape=="circle" {
         gui.paint_rounded_rect(x-size,cy-size,2.0*size,2.0*size,size,ink)
      } elif shape=="diamond" {
         gui.paint_triangles([x,cy-size,ink,x+size,cy,ink,x,cy+size,ink,x,cy-size,ink,x,cy+size,ink,x-size,cy,ink])
      } else {
         gui.paint_rounded_rect(x-size,cy-size,2.0*size,2.0*size,3.0*z,ink)
      }
      i+=1
   }
}

fn _inside(list r,f64 x,f64 y) bool {
   x>=float(r[0]) && y>=float(r[1]) && x<float(r[0])+float(r[2]) && y<float(r[1])+float(r[3])
}

fn demo_event(dict st,int typ,dict data) bool {
   "Route events for the visible demo before gui.feed_event; true means the event was claimed. No hotbox key captures while a text field or another popup owns focus. Pointer events still use the GUI's framebuffer-space coordinates."
   def h=st.get("hotbox",nil)
   if !is_dict(h) { return false }
   if typ==EVENT_FOCUS_OUT {
      cancel(h)
      st["hotbox_was_down"]=false
      st["hotbox_skip_char"]=false
      return false
   }
   if gui.editing_text() || gui.any_popup_open() {
      cancel(h)
      st["hotbox_skip_char"]=false
      return false
   }
   if typ==EVENT_KEY_CHAR || typ==EVENT_KEY_CHAR_MODS {
      if st.get("hotbox_skip_char",false) {
         st["hotbox_skip_char"]=false
         return true
      }
      if !is_open(h) { return false }
      def cp=int(data.get("char",data.get("codepoint",0)))
      if cp>31 && cp!=127 { _demo_action(st,keyboard(h,0,str.chr(cp))) }
      return true
   }
   if typ!=EVENT_KEY_PRESSED { return false }
   st["hotbox_skip_char"]=false
   def key=int(data.get("key",0))
   def mods=int(data.get("mods",data.get("mod",0)))
   if (mods & (MOD_CONTROL|MOD_ALT|MOD_SUPER|MOD_META))!=0 { return false }
   if key==KEY_F8 && !is_open(h) {
      def r=st.get("hotbox_scope",[])
      def xy=gui.mouse_xy()
      if r.len<4 || !_inside(r,float(xy[0]),float(xy[1])) || gui.active_id()!="" { return false }
      if gui.top_window_at(float(xy[0]),float(xy[1]))!=st.get("hotbox_owner","") { return false }
      gui.clear_focus()
      return open_context(h,to_str(st.get("hotbox_context","Model")),float(r[0])+float(r[2])*0.5,float(r[1])+float(r[3])*0.5,false,gui.scale())
   }
   if !is_open(h) { return false }
   if key==KEY_F8 { cancel(h) return true }
   if h["mode"]=="pie" && (key==KEY_SLASH || (key>=KEY_1 && key<=KEY_8)) { st["hotbox_skip_char"]=true }
   _demo_action(st,keyboard(h,key))
   true
}

fn draw_demo(dict st) {
   "Interactive gallery example; owns only its passed demo state. Primary press/flick on the preview, click Open pie or press F8 over the preview. Route demo_event before GUI delivery for keyboard and focus-loss handling. Commands change the object preview."
   if !is_dict(st.get("hotbox",nil)) { st["hotbox"]=_demo_registry() }
   def h=st["hotbox"]
   def z=gui.scale()
   _=set_enabled(h,"remove",int(st.get("hotbox_objects",1))>1)
   _=set_enabled(h,"clone",int(st.get("hotbox_objects",1))<5)
   _=set_enabled(h,"larger",float(st.get("hotbox_size",1.0))<2.0)
   _=set_enabled(h,"smaller",float(st.get("hotbox_size",1.0))>0.45)
   gui.text("Marking menus")
   gui.text_colored("Press and drag in the preview, release to apply. Tap for click mode.","text_dim")
   gui.text_colored("1–8 / arrows + Enter · type to search · Esc to cancel","text_dim")
   if gui.button("hotbox.context", "Context: "+to_str(st.get("hotbox_context","Model"))) {
      st["hotbox_context"]=st.get("hotbox_context","Model")=="Model" ? "View" : "Model"
      cancel(h)
   }
   if gui.remaining_w()>=420.0*z { gui.same_line() }
   def launch=gui.button("hotbox.open","Open pie")
   if gui.remaining_w()>=420.0*z { gui.same_line() }
   def launch_search=gui.button("hotbox.search","Search / Recent")
   def r=gui.grid_canvas("hotbox.preview","",0.0,320.0*z,24.0*z)
   def cx=float(r[0])+float(r[2])*0.5,cy=float(r[1])+float(r[3])*0.5
   st["hotbox_scope"]=r
   st["hotbox_owner"]=gui.top_window_at(cx,cy)
   def radius=max(32.0*z,min(124.0*z,min(float(r[2]),float(r[3]))*0.46))
   def mouse=gui.mouse_xy()
   def mx=float(mouse[0]),my=float(mouse[1])
   def down=gui.mouse_down()
   def was=bool(st.get("hotbox_was_down",false))
   st["hotbox_was_down"]=down
   if gui.editing_text() || gui.any_popup_open() {
      cancel(h)
   } else {
      if launch || launch_search {
         gui.clear_focus()
         _=open_context(h,to_str(st.get("hotbox_context","Model")),cx,cy,false,z)
         if launch_search { _=search(h) }
      }
      elif !is_open(h) && down && !was && gui.active_id()=="" {
         ;; A quick motion and press can arrive together. Decide ownership
         ;; from the original press, not the current flick destination.
         def origin=gui.mouse_press_xy()
         def ox=float(origin[0]),oy=float(origin[1])
         if _inside(r,ox,oy) && gui.top_window_at(ox,oy)==st["hotbox_owner"] {
            gui.clear_focus()
            _=open_context(h,to_str(st.get("hotbox_context","Model")),ox,oy,true,z)
         }
      }
      elif is_open(h) {
         mut result=""
         def elapsed=clamp(gfx.get_delta_time(),0.001,0.1)
         if !down && was { result=pointer(h,"release",mx,my,elapsed,radius) }
         elif down && !was { result=pointer(h,"press",mx,my,0.0,radius) }
         elif down || !was { result=pointer(h,"move",mx,my,elapsed,radius) }
         if result!="" { _demo_action(st,result) }
      }
   }
   if is_open(h) && !h["down"] {
      ;; Sticky menus can be moved inside the preview after a tap near its
      ;; edge. A held stroke must retain its exact press origin.
      def left=float(r[0])+radius+2.0*z,top=float(r[1])+radius+2.0*z
      def right=float(r[0])+float(r[2])-radius-2.0*z,bottom=float(r[1])+float(r[3])-radius-2.0*z
      h["cx"]=clamp(float(h["cx"]),min(left,cx),max(right,cx))
      h["cy"]=clamp(float(h["cy"]),min(top,cy),max(bottom,cy))
   }
   gui.push_clip_rect(r)
   if !st.get("hotbox_grid",true) { gui.paint_rect(float(r[0]),float(r[1]),float(r[2]),float(r[3]),gui.theme_color_u32("bg_canvas")) }
   _demo_objects(st,r,z)
   if is_open(h) { _=paint(h,radius) }
   else {
      gui.paint_text(float(r[0])+12.0*z,float(r[1])+9.0*z,"Press or flick to open",gui.theme_color_u32("text_dim"),true)
      gui.paint_text(float(r[0])+12.0*z,float(r[1])+27.0*z,"F8 opens a centered pie",gui.theme_color_u32("text_faint"),true)
   }
   gui.pop_clip_rect()
   def last=command(h,to_str(st.get("hotbox_last","")))
   gui.text(last.len>0 ? "Applied: "+to_str(last["label"])+"  ·  "+to_str(st.get("hotbox_count",0))+" actions" : "No command applied")
   if last.len>0 { gui.text_colored(last["detail"],"text_dim") }
}
