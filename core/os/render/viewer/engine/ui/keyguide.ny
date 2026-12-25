;; Viewport help owns its own filter and page. No gameplay or GUI state.
module core.os.render.viewer.engine.ui.keyguide(is_open,toggle,press,draw,count)
use core
use core.str as str
use core.os.render as gfx
use core.os.render.window.consts as key
use core.os.render.viewer.toolkit.gui as gui

def list entries=[
   ["Movement","W A S D","Move"],["Movement","Shift","Sprint"],["Movement","Space","Jump / mantle / vault"],
   ["Movement","Ctrl","Crouch / slide while running"],["Movement","Hold H","Grapple / release to detach"],["Movement","C","Prone / crawl"],
   ["Movement","Z","Roll / queue landing roll"],["Movement","Double-tap W A S D","Dash (once per jump in the air; pad: click L3 twice)"],["Movement","Shift + W","Run along wall in air"],
   ["Movement","Space","Push away from wall"],["Movement","Hold Space","Catch reachable ledge"],["Movement","Q / E","Lean left / right"],["Movement","F5","First person, behind, in front, free"],
   ["Practice","1 / 2 / 3 / 4 / 5","Pulse / Relay / Fan / Ridge / Katana"],["Practice","0","Holster weapon"],
   ["Practice","Gravity muzzle","Hold RMB to lift, LMB to push"],["Practice","R + mouse","Rotate lifted prop, Q / E roll"],
   ["Practice","Scroll","Adjust lift distance while carrying"],["Practice","Gates muzzle","LMB blue, RMB amber"],
   ["Practice","Grapple muzzle","Hold LMB to pull"],["Practice","Unarmed LMB","Alternate punches"],["Movement","Space / Ctrl","Swim up / dive"],["Practice","Wheel","Cycle carried weapons"],
   ["Practice","F","Pick up / set down / open a crate / keypad"],["Practice","Hold F","Throw harder"],["Practice","R","Reload"],["Practice","Tap Tab","Hands / previous weapon"],["Practice","Hold Tab","Weapon wheel"],
   ["Practice","Left mouse","Fire / hold for Relay"],["Practice","Right mouse","Aim down sights"],["Practice","B","Ragdoll / recover"],
   ["Camera","F2","Walk / fly in Museum"],["Camera","Esc","Release pointer / cancel"],
   ["Camera","Right drag","Fly and look"],["Camera","Space / Ctrl","Fly up / down"],["Camera","E / Q","Up / down in right drag"],
   ["Camera","Middle drag","Pan"],["Camera","Alt + drag","Orbit with left / middle"],["Camera","F","Frame selection"],
   ["Editor","F4","Show / hide editor"],["Editor","M","Camera map"],["Editor","1 - 9","Recall saved camera"],
   ["Editor","Ctrl + S","Save camera copy"],["Editor","Ctrl + K","Open assets"],["Editor","Ctrl + O","Open files"],
   ["Editor","Alt + number","Focus inspector tab"],["Editor","Ctrl + / - / 0","Zoom in / out / reset"],
   ["Editor","Ctrl + Z / Y","Undo / redo"],["Editor","Q","Select tool"],
   ["Editor","Page Up / Down","Previous / next model"],["Editor","Ctrl + 1-4","Focus editor panel"],
   ["Editor","/","Search assets"],["Editor","Ctrl + P / F","Search assets"],["Editor","Ctrl Shift G / M","Return to code"],
   ["Physics","Space","Play / pause"],["Physics",".","Step simulation"],
   ["Console","Enter","Run command"],["Transform","G / R / S","Move / rotate / scale"],["Transform","W / E / T","Choose gizmo"],
   ["Transform","1 / 2 / 3","Selected gizmo mode"],["Transform","X / Y / Z","Constrain axis"],
   ["Transform","Shift + Tab","Toggle snapping"],["Transform","Shift / Ctrl","Fine / snap during drag"],
   ["Transform","Enter / Esc","Confirm / cancel"],["Pose","Ctrl + Tab","Toggle pose tools"],
   ["Pose","R / Alt + R","Rotate / reset joint"],["Mesh","G","Move vertices"],["Mesh","Ctrl + S","Save mesh"],
   ["Pose, mesh","Ctrl + Z","Undo"],["Pose, mesh","Ctrl + Y","Redo"],["Pose, mesh","Ctrl Shift Z","Redo"],
   ["Tools","F3","Live view"],["Tools","F3 + Tab / arrows","Next live view page"],
   ["Guide","Arrows / Tab","Change page"],["Guide","Backspace","Erase one character"],["Guide","Delete","Clear search"],["Tools","F1","Controls guide"],["Tools","Shift + F3","Live view details"],["Tools","F5","Save frame"],
   ["Tools","F6","Print GUI probe"],["Tools","F7","Rebuild GUI layout"]
]

mut visible=false
mut str query=""
mut list found=[]
mut int page=0
mut int pages=1

fn is_open() bool { visible }

fn count() int { found.len }

fn _filter() {
   page=0
   pages=1
   found=[]
   for item in entries {
      if query=="" || str.find(str.lower(item[0]+" "+item[1]+" "+item[2]),query)>=0 { found=found.append(item) }
   }
}

fn toggle() {
   visible=!visible
   query=""
   if visible { _filter() }
}

fn press(int code) {
   if code==key.KEY_ESCAPE || code==key.KEY_F1 { toggle() return }
   if code==key.KEY_RIGHT || code==key.KEY_PAGE_DOWN || code==key.KEY_TAB { page=(page+1)%pages return }
   if code==key.KEY_LEFT || code==key.KEY_PAGE_UP { page=(page+pages-1)%pages return }
   if code==key.KEY_BACKSPACE && query.len>0 { query=str.str_slice(query,0,query.len-1) }
   elif code==key.KEY_DELETE { query="" }
   elif query.len<24 && code>=key.KEY_A && code<=key.KEY_Z { query+=str.str_slice("abcdefghijklmnopqrstuvwxyz",code-65,code-64) }
   elif query.len<24 && code>=key.KEY_0 && code<=key.KEY_9 { query+=str.str_slice("0123456789",code-48,code-47) }
   elif query.len<24 && code==key.KEY_SPACE && query.len>0 { query+=" " }
   else { return }
   _filter()
}

fn _width(any font,str text) f64 { float(gfx.measure_text_fast(font,text)[0]) }

;; The laid out page: text as batched runs and boxes as [x,y,w,h,radius,color].
;; It is rebuilt only when something it depends on changes.
mut list _runs=[]
mut list _title=[]
mut list _boxes=[]
mut str _shown=""
mut f64 _w=0.0
mut f64 _h=0.0
mut int _look= -1

fn _text(str text,f64 x,f64 y,int color) { _runs=_runs.append(text).append(x).append(y).append(color) }

fn _box(f64 x,f64 y,f64 w,f64 h,f64 radius,int color) { _boxes=_boxes.append([x,y,w,h,radius,color]) }

fn _layout(any font,f64 width,f64 height) {
   def int ink=gui.theme_color_u32("text"),dim=gui.theme_color_u32("text_dim"),accent=gui.theme_color_u32("accent")
   def f64 text=gfx.font_line_height(int(font)),row=text+10.0,u=text/18.0
   def int cols=width>=1010.0*u && found.len>15 ? 2 : 1
   def f64 limit=(cols==2 ? 1100.0 : 590.0)*u
   def f64 w=width-32.0<limit ? width-32.0 : limit
   def f64 head=104.0*u,foot=42.0*u
   def int full=(found.len+cols-1)/cols
   def f64 desired=head+foot+row*float(full>1 ? full : 1)
   def f64 h=height-36.0<desired ? height-36.0 : desired
   def f64 x=(width-w)*0.5,y=(height-h)*0.5
   def f64 room=(h-head-foot)/row
   def int rows=room>=1.0 ? int(room+0.001) : 1
   def int size=rows*cols
   pages=found.len>0 ? 1+int((found.len-1)/size) : 1
   if page>=pages { page=0 }
   _runs=[]
   _boxes=[]
   _box(x-1.0,y-1.0,w+2.0,h+2.0,10.0*u,gui.theme_color_u32("border"))
   _box(x,y,w,h,10.0*u,gui.theme_color_u32("popup",1.0))
   _title=["Controls",x+20.0*u,y+13.0*u,ink]
   def close="F1 / Esc   Close"
   if w>350.0*u { _text(close,x+w-20.0*u-_width(font,close),y+17.0*u,dim) }
   _box(x+16.0*u,y+52.0*u,w-32.0*u,row+4.0*u,6.0*u,gui.theme_color_u32("surface"))
   def f64 find=y+54.0*u+5.0
   _text(query=="" ? "Type to search" : query,x+28.0*u,find,query=="" ? dim : ink)
   if query!="" { _box(x+30.0*u+_width(font,query),find,1.5,text,0.0,accent) }
   if w>440.0*u {
      def total=to_str(found.len)+(found.len==1 ? " match" : " matches")
      _text(total,x+w-28.0*u-_width(font,total),find,dim)
   }
   if found.len==0 { _text("No matches. Delete clears the search.",x+22.0*u,y+head+6.0*u,dim) }
   def f64 cw=(w-20.0*u)/float(cols)
   def int stripe=gui.theme_color_u32("surface",0.55),cap_color=gui.theme_color_u32("surface_active")
   for i in range(size) {
      def int index=page*size+i
      if index>=found.len { break }
      def item=found[index]
      def int line=i%rows
      def f64 px=x+10.0*u+float(int(i/rows))*cw,py=y+head+float(line)*row
      if line%2==0 { _box(px+4.0*u,py,cw-8.0*u,row-1.0,5.0*u,stripe) }
      def bool wide=cw>=480.0*u
      def f64 offset=(wide ? 116.0 : 10.0)*u
      ;; Name a group once, where it starts on this column.
      if wide && (line==0 || found[index-1][0]!=item[0]) { _text(item[0],px+14.0*u,py+5.0,dim) }
      def f64 cap=_width(font,item[1])+14.0*u
      _box(px+offset,py+2.0,cap,row-5.0,5.0*u,cap_color)
      _text(item[1],px+offset+7.0*u,py+5.0,accent)
      _text(item[2],px+offset+(cap+14.0*u>168.0*u ? cap+14.0*u : 168.0*u),py+5.0,ink)
   }
   _text(w>440.0*u ? "Left / Right   Change page       Delete   Clear" : "Arrows   Page",x+20.0*u,y+h-30.0*u,dim)
   def place=to_str(page+1)+" / "+to_str(pages)
   _text(place,x+w-20.0*u-_width(font,place),y+h-30.0*u,accent)
}

fn draw(any font,any title,f64 width,f64 height) {
   if !visible || width<160.0 || height<140.0 { return }
   ;; The editor palette and the loaded font size drive everything, so the
   ;; guide follows theme and zoom changes.
   def int look=gui.theme_revision()*4096+int(font)*64+page
   if look!=_look || width!=_w || height!=_h || query!=_shown || _runs.len==0 {
      _layout(font,width,height)
      _look=gui.theme_revision()*4096+int(font)*64+page
      _w=width
      _h=height
      _shown=query
   }
   gfx.draw_rect(0.0,0.0,width,height,gui.theme_color_u32("bg_canvas",0.62))
   for b in _boxes { gfx.draw_rect_rounded_sdf(b[0],b[1],b[2],b[3],b[4],b[5]) }
   _=gfx.draw_text_runs_flat_colors(int(title),_title)
   _=gfx.draw_text_runs_flat_colors(int(font),_runs)
}
