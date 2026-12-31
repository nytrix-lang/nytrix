;; Saved cameras are the source of truth. No numeric scene or camera offsets.
module core.os.render.viewer.engine.editor.wayfinding(plan, matches, compare, draw)
use core
use core.str as str
use core.math (max, min)
use core.os.render.viewer.interface.toolkit.gui as gui
use core.os.render.viewer.engine.shots as shots
use core.os.render.viewer.graphics.assets.catalog as assets

def list destinations = [
   ["Wing E","E   Spectrum"], ["Wing F","F   Kinetics"],
   ["Wing C","C   Optics"], ["Wing D","D   Microstructure"],
   ["Wing A","A   Surface"], ["Wing B","B   Texture"],
   ["Prism Court","Entrance court"], ["Classic Forms","Classic forms"],
   ["Museum / Campus","Campus"], ["Museum / East concourse","Motion Lab"]
]

fn plan(dict book) list {
   "Build the promenade only for a complete set of museum pavilions."
   mut links=[]
   for destination in destinations {
      def index=shots.resolve(book,-1,to_str(destination.get(0)))
      if index<0 { return [] }
      links=links.append(index)
   }
   links
}

fn matches(list names,str query) list {
   "Keep original camera indices through filtering and display-name cleanup."
   def q=str.lower(str.strip(query)).replace("_"," ")
   mut result=[]
   mut i=0
   for name in names {
      if q.len==0 || q==to_str(i+1) || str.find(str.lower(to_str(name)).replace("_"," "),q)>=0 {
         result=result.append(i)
      }
      i+=1
   }
   result
}

fn _plan(dict book,int current) int {
   if !book.contains("promenade") { book["promenade"]=plan(book) }
   def links=book.get("promenade",[])
   def scale=gui.scale()
   if links.len==0 || gui.remaining_w()<208.0*scale { return -1 }
   def h=32.0*scale
   def gap=5.0*scale
   gui.spacer_px(5.0*h+6.0*gap)
   def r=gui.last_item_rect()
   def x,y,w=float(r.get(0)),float(r.get(1)),float(r.get(2))
   def width=(w-6.0*gap)*0.5
   def cx=x+w*0.5
   def dim=gui.theme_color("border")
   def accent=gui.theme_color("accent")
   def selected={"active":{"background":gui.theme_color("press"),"border":accent,"text":accent}}
   gui.paint_rect(cx-1.0,y+gap+h*0.5,2.0,4.0*(h+gap),dim)
   mut clicked=-1
   mut i=0
   def view=current>=0 ? book.get("views",[]).get(current,{}) : {}
   def extra=view.get("extras",{})
   def wing=is_dict(extra) ? to_str(extra.get("pavilion","")) : ""
   while i<links.len {
      def col=i%2
      def top=y+gap+float((i-col)/2)*(h+gap)
      def left=col==0 ? x+gap : cx+2.0*gap
      def idx=int(links.get(i))
      def here=current==idx || (i<6 && wing.len==1 && "Wing "+wing==destinations.get(i).get(0))
      def label=to_str(destinations.get(i).get(1))
      def caption=width<118.0*scale && i<6 ? str.str_slice(label,0,1) : label
      gui.paint_rect(col==0 ? left+width : cx,top+0.5*h-1.0,2.0*gap,2.0,here ? accent : dim)
      if gui.button_at("waypoint_"+to_str(i),caption,[left,top,width,h],here ? selected : nil) { clicked=idx }
      if caption!=label { gui.tooltip(label) }
      i+=1
   }
   clicked
}

;; Store the two authored camera indices in this scene's shot catalog.
;; A recall still goes through the normal lens, gizmo and navigation reset.
fn compare(dict book,int current,int slot,bool pin) int {
   def int count=book.get("names",[]).len
   if slot<0 || slot>1 { return -1 }
   def str key=slot==0 ? "preview_a" : "preview_b"
   if pin {
      if current>=0 && current<count { book[key]=current }
      return -1
   }
   def int value=int(book.get(key,-1))
   value>=0 && value<count ? value : -1
}

fn _comparison(dict book,int current) int {
   def names=book.get("labels",book["names"])
   if names.len<2 { return -1 }
   mut int target=-1
   def bool wide=gui.remaining_w()>=310.0*gui.scale()
   if wide { gui.layout_row([0.0,66.0*gui.scale(),0.0,66.0*gui.scale()],4.0*gui.scale()) }
   for slot in range(2) {
      def str id=slot==0 ? "A" : "B"
      def int pin=compare(book,current,slot,false)
      if !wide { gui.layout_row([0.0,58.0*gui.scale()],4.0*gui.scale()) }
      gui.begin_disabled(pin<0)
      if gui.segment("recall"+id,id+(pin<0 ? "  —" : "  "+to_str(pin+1)),pin>=0 && pin==current,0.0,25.0*gui.scale(),true) { target=pin }
      gui.end_disabled()
      gui.tooltip(pin>=0 ? "Recall "+to_str(names[pin]) : "Choose a saved view and pin it here")
      gui.begin_disabled(current<0 || current>=names.len || current==pin)
      if gui.button("pin"+id,"Set "+id,0.0,25.0*gui.scale()) { _=compare(book,current,slot,true) }
      gui.end_disabled()
      gui.tooltip("Remember the last recalled camera for comparison")
   }
   gui.finish_layout_row()
   target
}

fn draw(dict book,int current) int {
   def names=book.get("names",[])
   if names.len==0 { return -1 }
   mut chosen=_comparison(book,current)
   def int link=_plan(book,current)
   if link>=0 { chosen=link }
   def last=to_str(book.get("view_query",""))
   def query=gui.input_text("view_search","",last,"Find a view or camera number",0.0)
   if last!=query || !book.contains("view_results") {
      book["follow_camera"]=-1
      book["view_query"]=query
      book["view_results"]=matches(names,query)
      gui.scroll_area_ensure_visible("view_results",0.0,1.0,120.0)
   }
   def rows=book.get("view_results",[])
   if rows.len==0 {
      gui.text_colored("No matching views.","text_dim")
      if gui.button("clear_views","Clear search",128.0) {
         book["view_query"]=""
         book["view_results"]=matches(names,"")
      }
      return chosen
   }
   def h=max(106.0,min(float(rows.len)*30.0+4.0,gui.remaining_h(12.0)))
   def step=26.0+gui.layout_gap()
   gui.set_scroll_area_content_hint("view_results",float(rows.len)*step+4.0)
   if current>=0 && query.len==0 && book.get("follow_camera",-1)!=current {
      gui.scroll_area_ensure_visible("view_results",float(current)*step,float(current+1)*step,h-8.0)
      if book.contains("list_ready") { book["follow_camera"]=current }
   }
   book["list_ready"]=true
   gui.begin_scroll_area("view_results",0.0,h)
   def range=assets.virtual_row_range(rows.len,step,gui.scroll_area_visible_h(),gui.scroll_area_scroll_y(),2)
   mut i=int(range.get(0))
   def end=min(rows.len,int(range.get(1)))
   if i>0 { gui.spacer_px(float(i)*step) }
   while i<end {
      def idx=int(rows.get(i))
      def label=to_str(book.get("labels",names).get(idx))
      if gui.selectable("saved_view_"+to_str(idx),to_str(idx+1)+"    "+label,current==idx,0.0,26.0) { chosen=idx }
      i+=1
   }
   if end<rows.len { gui.spacer_px(float(rows.len-end)*step) }
   gui.end_scroll_area()
   chosen
}
