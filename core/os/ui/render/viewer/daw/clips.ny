;; The launch matrix and arrangement use the same per-note preview.
module core.os.ui.render.viewer.daw.clips(matrix,arrangement)
use core
use core.math (min,max)
use core.os.sound.daw.engine as engine
use core.os.sound.daw.timeline as tl
use core.os.ui.render.viewer.daw.session as session
use core.os.ui.render.viewer.daw.tracker as tracker
use core.os.ui.render.viewer.gui as gui

fn _preview(dict track,int clip,int count,list rect,int play,f64 scale) {
   def notes=track["patterns"][clip]
   def x,y=float(rect[0])+4.0*scale,float(rect[1])+6.0*scale
   def unit=(float(rect[2])-8.0*scale)/float(count)
   def height=float(rect[3])-12.0*scale
   def ink=gui.theme_color("accent")
   def dim=gui.theme_color("text_dim")
   mut low,high=127,0
   for i in range(count) {
      def int note=int(notes.get(i))
      if note>0 { low=min(low,note) high=max(high,note) }
   }
   if high==0 {
      gui.paint_rect(x,y+height*0.5,unit*float(count),scale,gui.theme_color("border"))
      return
   }
   for i in range(count) {
      def int n=int(notes.get(i))
      def left=x+unit*float(i)
      if i==play { gui.paint_rect(left,y,scale,height,gui.theme_color("ok")) }
      if n==0 { continue }
      def f64 t=high==low ? 0.5 : float(high-n)/float(high-low)
      def int cmd=int(track["commands"][clip*tl.STEPS+i])
      gui.paint_rect(left,y+t*(height-3.0*scale),max(1.0,unit-scale),3.0*scale,cmd>=256 && cmd<310 ? dim : ink)
   }
}

fn matrix(dict s,f64 scale) {
   def ptr e=s.get("engine",0)
   def song=s["doc"]
   def tracks=song["tracks"]
   def bar=song["bars"][int(s["bar"])]
   def int count=int(bar[2])*16/int(bar[3])
   def int play=e ? engine.play_cell(e) : -1
   def labels=["Song","Scene A","Scene B","Scene C","Scene D"]
   def gap=4.0*scale
   def gutter=94.0*scale
   def col=(gui.remaining_w()-gutter)/5.0
   def stride=61.0*scale
   def normal=tracker.style("surface","text")
   def on=tracker.style("surface_active","accent")
   def queued=tracker.style("surface_active","warn")
   gui.text_colored("Launch a scene or a single clip    /    Changes land on the next bar","text_dim")
   gui.spacer_px(36.0*scale+float(tracks.len)*stride)
   def box=gui.last_item_rect()
   def x,y=float(box[0]),float(box[1])
   mut lanes=[]
   for i in range(5) {
      if gui.button_at("scene"+to_str(i),labels[i],[x+gutter+col*float(i),y,col-gap,30.0*scale],on) {
         _=session.scene(s,i-1)
      }
   }
   for lane in range(song["tracks"].len) {
      def int state=engine.clip_state(e,lane)
      def int pending=(state>>8)-1
      def id="launch"+to_str(lane)
      def t=tracks.get(lane)
      def top=y+36.0*scale+stride*float(lane)
      lanes=lanes.append([x,top,x+gutter+col*5.0,top+stride,lane])
      if gui.button_at(id,t["name"],[x,top,gutter-gap,stride-gap],s["track"]==lane ? on : normal) { s["track"]=lane }
      for i in range(5) {
         def active=(state&255)==i
         def left=x+gutter+float(i)*col
         def rect=[left,top,col-gap,stride-gap]
         if gui.button_at(id+"."+to_str(i),i==0 ? "Song" : "",rect,pending==i ? queued : (active ? on : normal)) {
            s["track"]=lane
            _=session.launch(s,lane,i-1)
         }
         if gui.item_hovered() { _=gui.tooltip(t["name"]+"   /   "+labels[i]) }
         if i>0 { _preview(t,i-1,count,rect,active && play>=0 ? play&31 : -1,scale) }
         if active || pending==i {
            gui.paint_rect(left+gap,top+stride-gap*2.0,col-gap*3.0,2.0*scale,gui.theme_color(pending==i ? "warn" : "ok"))
         }
      }
   }
   s["lanes"]=lanes
   gui.text_colored("Green   Active      Amber   Queued      Song   Follow arrangement","text_dim")
}

fn arrangement(dict s,f64 scale) {
   def song=s["doc"]
   def bars=song["bars"]
   def gutter=82.0*scale
   def col=(gui.remaining_w()-gutter)/float(bars.len)
   def normal=tracker.style("surface","text")
   def current=tracker.style("surface_active","accent")
   gui.spacer_px(180.0*scale)
   def box=gui.last_item_rect()
   def x,y=float(box[0]),float(box[1])
   for lane in range(song["tracks"].len) {
      def t=song["tracks"].get(lane)
      def top=y+float(lane)*30.0*scale
      if gui.button_at("arrTrack"+to_str(lane),t["name"],[x,top,gutter-3.0*scale,27.0*scale],s["track"]==lane ? current : normal) { s["track"]=lane }
      for i in range(bars.len) {
         def b=bars.get(i)
         def rect=[x+gutter+col*float(i),top,col-3.0*scale,27.0*scale]
         if gui.button_at("clip"+to_str(lane)+"."+to_str(i),"",rect,i==s["bar"] ? current : normal) {
            session.select_bar(s,i)
            s["track"]=lane s["tab"]=1
         }
         _preview(t,int(b[0]),int(b[2])*16/int(b[3]),rect,-1,scale)
         if gui.item_hovered() { _=gui.tooltip("Edit "+t["name"]+"   /   Bar "+to_str(i+1)) }
      }
   }
}
