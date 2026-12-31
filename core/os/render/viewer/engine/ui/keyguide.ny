;; Viewport help owns its own filter and page. No gameplay or GUI state.
module core.os.render.viewer.engine.ui.keyguide(is_open,toggle,press,draw,count)
use core
use core.str as str
use core.os.render as gfx
use core.os.render.window.consts as key
use core.os.render.viewer.interface.toolkit.gui as gui
use core.os.render.viewer.engine.ui.bindings as bindings
use core.os.render.viewer.engine.world.player.pad as pad

def list entries=[
   ["Movement","W A S D","Move"],["Movement","Shift","Sprint"],["Movement","Space","Jump / mantle / vault"],
   ["Movement","Ctrl","Crouch / slide while running"],["Movement","Hold H","Grapple / release to detach"],["Movement","C","Prone / crawl"],
   ["Movement","Z","Ground roll / front flip in air"],["Movement","S + Z","Backflip in air"],["Movement","A / D + Z","Side flip in air"],["Movement","W A S D","Double-tap to dash, once in air"],["Movement","Shift + W","Run along wall in air"],
   ["Movement","Space","Push away from wall"],["Movement","Hold Space","Catch reachable ledge"],["Movement","Q / E","Lean left / right"],["Movement","F5","Cycle camera view"],["Movement","Space / Ctrl","Swim up / dive"],
   ["Movement","Hold Tab","Select wings to equip or fold"],["Movement","Space","Triple-jump in the air to glide"],
   ["Movement","A / D","Bank in flight"],["Movement","Z","Barrel roll in flight"],["Movement","S + Z","Loop in flight"],
   ["Movement","Space","Boost in flight"],["Movement","Ctrl","Fold wings"],["Movement","Space twice","Launch at water surface"],
   ["Practice",", / .","Rewind / forward"],["Practice","L3 + D-pad left","Rewind, then left / right to seek"],
   ["Practice","Enter / A","Resume from here"],["Practice","Backspace / B","Return to latest checkpoint"],
   ["Practice","T","Inspect weapon / buy parts and finishes"],
   ["Practice","D-pad Up","Open attachments or building palette"],
   ["Practice","F","Drive nearby car / exit"],
   ["Practice","Triangle / Y","Enter nearby car"],
   ["Building","Middle mouse","Pick the targeted block"],
   ["Building","T","Select material or brush"],
   ["Practice","1 to 6","Pulse, Relay, Fan, Ridge, Katana, AK-12"],["Practice","0","Holster weapon"],
   ["Practice","Gravity muzzle","Hold RMB to lift, LMB to push"],["Practice","R + mouse","Rotate lifted prop, Q / E roll"],
   ["Practice","Scroll","Adjust lift distance"],["Practice","Gates muzzle","LMB blue, RMB amber"],
   ["Practice","Grapple muzzle","Hold LMB to pull"],["Practice","Unarmed LMB","Alternate punches"],["Practice","Wheel","Cycle carried weapons"],
   ["Practice","F","Use / pick up / set down"],["Practice","Hold F","Throw harder"],["Practice","R","Reload"],["Practice","Tap Tab","Hands / previous weapon"],["Practice","Hold Tab","Weapon wheel"],
   ["Practice","Left mouse","Fire / hold for Relay"],["Practice","Right mouse","Aim down sights"],["Practice","B","Ragdoll / recover"],
   ["Practice","Esc","Pause / resume"],["Practice","X","Bash with a firearm"],["Practice","G","Drop"],
   ["Practice","V","Frag grenade"],["Practice","Y","Stun grenade"],["Practice","L","Smoke grenade"],["Practice","K","Sticky charge"],
   ["Camera","F2","Walk / fly in Museum"],["Camera","Esc","Release pointer / cancel"],
   ["Camera","Right drag","Fly and look"],["Camera","Space / Ctrl","Fly up / down"],["Camera","E / Q","Up / down in right drag"],
   ["Camera","Middle drag","Pan"],["Camera","Alt + drag","Orbit with left / middle"],["Camera","F","Frame selection"],
   ["Editor","F1","Show / hide editor"],["Editor","M","Camera map"],["Editor","1 - 9","Recall saved camera"],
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
   ["Editing","Ctrl + Z","Undo"],["Editing","Ctrl + Y","Redo"],["Editing","Ctrl Shift Z","Redo"],
   ["Tools","F3","Live view"],["Tools","F3 + Tab","Next live view page"],
   ["Guide","Arrows / Tab","Change page"],["Guide","Backspace","Erase one character"],["Guide","Delete","Clear search"],["Tools","Shift + F3","Live view details"],["Tools","F5","Save frame"],
   ["Tools","F6","Print GUI probe"],["Tools","F7","Rebuild GUI layout"]
]

mut visible=false
mut str query=""
mut list found=[]
mut int page=0
mut int pages=1

fn is_open() bool { visible }

fn count() int { found.len }

;; Resolve play shortcuts once on open. Studio shortcuts are independent
;; of the player's remaps, even where they use the same physical key.
mut list _catalog=[]

fn _play_keys(str label) str {
   mut str result=""
   for token in str.split(label," ") {
      mut int code=0
      if token=="Ctrl" { code=key.KEY_LEFT_CONTROL }
      elif token=="Shift" { code=key.KEY_LEFT_SHIFT }
      elif token=="Space" { code=key.KEY_SPACE }
      elif token=="Tab" { code=key.KEY_TAB }
      elif token.len==1 && str.ord(token)>=65 && str.ord(token)<=90 { code=str.ord(token) }
      def int actual=code>0 ? bindings.physical(code) : 0
      if result!="" { result+=" " }
      result+=(code==actual ? token : bindings.key_label(actual))
   }
   result
}

fn _filter() {
   page=0
   pages=1
   found=[]
   for item in _catalog {
      if query=="" || str.find(str.lower(item[0]+" "+item[1]+" "+item[2]),query)>=0 { found=found.append(item) }
   }
}

fn toggle() {
   visible=!visible
   query=""
   if visible {
      _catalog=[]
      for item in entries {
         def bool play=item[0]=="Movement" || item[0]=="Practice"
         def str cap=play && bindings.is_bound() ? _play_keys(item[1]) : item[1]
         _catalog=_catalog.append([item[0],cap,item[2]])
      }
      _filter()
      _look= -1
   }
}

fn press(int code) {
   if code==key.KEY_ESCAPE { toggle() return }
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

fn _width(any font,str text) f64 { float(gfx.measure_text_plain(int(font),text)) }

fn _fit(any font,str text,f64 room) str {
   if _width(font,text)<=room { return text }
   mut int n=text.len
   while n>0 {
      n-=1
      def str part=str.str_slice(text,0,n)+"..."
      if _width(font,part)<=room { return part }
   }
   ""
}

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
   def f64 line=gfx.font_line_height(int(font))
   def f64 text=line>0.0 ? line : 18.0,u=text/18.0,row=text+10.0*u
   def int cols=width>=1090.0*u && found.len>15 ? 2 : 1
   def f64 limit=(cols==2 ? 1320.0 : 660.0)*u
   def f64 w=width-32.0<limit ? width-32.0 : limit
   def bool compact=height<230.0*u
   def f64 head=(compact ? 50.0 : 104.0)*u,foot=(compact ? 32.0 : 42.0)*u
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
   _title=compact ? [] : ["Controls",x+20.0*u,y+13.0*u,ink]
   def close="Esc   Close"
   if !compact && w>350.0*u { _text(close,x+w-20.0*u-_width(font,close),y+17.0*u,dim) }
   def f64 search_y=y+(compact ? 8.0 : 52.0)*u
   _box(x+16.0*u,search_y,w-32.0*u,row+4.0*u,6.0*u,gui.theme_color_u32("surface"))
   def f64 find=search_y+7.0*u
   def str total=to_str(found.len)+(found.len==1 ? " match" : " matches")
   def f64 reserve=w>440.0*u ? _width(font,total)+16.0*u : 0.0
   def f64 available=w-60.0*u-reserve
   mut str shown=query=="" ? _fit(font,"Type to search",available) : query
   while shown.len>0 && _width(font,shown)>available { shown=str.str_slice(shown,1,shown.len) }
   _text(shown,x+28.0*u,find,query=="" ? dim : ink)
   if query!="" { _box(x+30.0*u+_width(font,shown),find,1.5,text,0.0,accent) }
   if reserve>0.0 { _text(total,x+w-28.0*u-_width(font,total),find,dim) }
   if found.len==0 { _text(_fit(font,"No matches. Delete clears the search.",w-44.0*u),x+22.0*u,y+head+5.0*u,dim) }
   def f64 cw=(w-20.0*u)/float(cols)
   def int stripe=gui.theme_color_u32("surface",0.55),cap_color=gui.theme_color_u32("surface_active")
   for i in range(size) {
      def int index=page*size+i
      if index>=found.len { break }
      def item=found[index]
      def int line=i%rows
      def f64 px=x+10.0*u+float(int(i/rows))*cw,py=y+head+float(line)*row
      if line%2==0 { _box(px+4.0*u,py,cw-8.0*u,row-1.0,5.0*u,stripe) }
      def bool wide=cw>=580.0*u
      def f64 offset=(wide ? 110.0 : 10.0)*u
      if wide && (line==0 || found[index-1][0]!=item[0]) { _text(item[0],px+14.0*u,py+5.0*u,dim) }
      def f64 room=cw-offset-12.0*u
      def f64 slot=room>410.0*u ? 184.0*u : room*0.42
      def str keys=_fit(font,item[1],slot-22.0*u)
      def f64 cap=_width(font,keys)+14.0*u
      _box(px+offset,py+2.0*u,cap,row-5.0*u,5.0*u,cap_color)
      _text(keys,px+offset+7.0*u,py+5.0*u,accent)
      _text(_fit(font,item[2],room-slot),px+offset+slot,py+5.0*u,ink)
   }
   def place=to_str(page+1)+" / "+to_str(pages)
   def f64 fy=y+h-(foot+text)*0.5
   def f64 space=w-54.0*u-_width(font,place)
   def str long_hint=pad.hints() ? "D-pad   Page     "+bindings.pad_label(pad.B,pad.playstation())+"   Back" : "Arrows   Page     Delete   Clear     Esc   Back"
   def str hint=_width(font,long_hint)<=space ? long_hint : (space>210.0*u ? "Arrows Page   Esc Back" : "Esc Back")
   _text(_fit(font,hint,space),x+20.0*u,fy,dim)
   _text(place,x+w-20.0*u-_width(font,place),fy,accent)
}

fn draw(any font,any title,f64 width,f64 height) {
   if !visible || width<160.0 || height<140.0 { return }
   ;; The editor palette and the loaded font size drive everything, so the
   ;; guide follows theme and zoom changes.
   def int look=gui.theme_revision()*4096+int(font)*64+page+(pad.hints() ? 2048 : 0)
   if look!=_look || width!=_w || height!=_h || query!=_shown || _runs.len==0 {
      _layout(font,width,height)
      _look=gui.theme_revision()*4096+int(font)*64+page+(pad.hints() ? 2048 : 0)
      _w=width
      _h=height
      _shown=query
   }
   gfx.draw_rect(0.0,0.0,width,height,gui.theme_color_u32("bg_canvas",0.62))
   for b in _boxes { gfx.draw_rect_rounded_sdf(b[0],b[1],b[2],b[3],b[4],b[5]) }
   if _title.len>0 { _=gfx.draw_text_runs_flat_colors(int(title),_title) }
   _=gfx.draw_text_runs_flat_colors(int(font),_runs)
}
