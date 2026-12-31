;; Responsive, state-independent geometry shared by editor chrome and input.
module core.os.render.viewer.apps.editor.ui.chrome(
   fit_rect, shell_layout, dock_layout, dock_resize_hit, dock_height,
   tab_strip, tab_hit, find_layout, find_rows, palette_rect, which_key_rect,
   completion_rect, modeline_layout, view_toolbar, preview_panes,
   panel_motion, panel_motion_busy, slide_right
)

use core
use core.math (min,max,clamp)
use core.os.render.viewer.apps.editor.ui.geom as geom

fn fit_rect(f64 x,f64 y,f64 w,f64 h,f64 sw,f64 sh,f64 margin=8.0,f64 slide=0.0) list {
   "Fits the final animated rectangle, including its offset, to the available viewport."
   def aw=max(0.0,sw),ah=max(0.0,sh)
   def mx=min(max(0.0,margin),max(0.0,(aw-1.0)*0.5))
   def my=min(max(0.0,margin),max(0.0,(ah-1.0)*0.5))
   def rw=clamp(w,0.0,max(0.0,aw-2.0*mx)),rh=clamp(h,0.0,max(0.0,ah-2.0*my))
   [clamp(x,mx,max(mx,aw-rw-mx)),clamp(y+slide,my,max(my,ah-rh-my)),rw,rh]
}

fn panel_motion(dict state,f64 target,int now_ns,bool snap=false,int max_step_ns=0) f64 {
   "A finite, monotonic transition. Retarget from the last presented value, never from time spent idle before the input."
   def f64 to=clamp(target,0.0,1.0)
   if snap || !state.contains("value") {
      state["value"]=to
      state["to"]=to
      state["start"]=-1
      return to
   }
   def previous=float(state["value"])
   if float(state.get("to",previous))!=to {
      state["from"]=previous
      state["to"]=to
      ;; Reversals remain continuous and a short remaining distance settles
      ;; promptly. Full open/close takes 200ms with no spring tail.
      def distance=previous>to ? previous-to : to-previous
      state["duration"]=int(80000000.0+120000000.0*distance)
      state["start"]=previous==to ? -1 : now_ns
      state["last_tick"]=now_ns
      return previous
   }
   mut int start=int(state.get("start",-1))
   if start<0 { return previous }
   ;; A cold resource upload or a hitch must not consume the entire
   ;; transition without presenting intermediate frames. Preserve normal
   ;; elapsed-time pacing; only discount excess time between slow frames.
   def gap=max(0,now_ns-int(state.get("last_tick",start)))
   if max_step_ns>0 && gap>max_step_ns {
      start+=gap-max_step_ns
      state["start"]=start
   }
   state["last_tick"]=now_ns
   def duration=int(state.get("duration",200000000))
   if now_ns-start>=duration {
      state["value"]=to
      state["start"]=-1
      return to
   }
   def f64 t=clamp(float(now_ns-start)/float(duration),0.0,1.0)
   def eased=t*t*(3.0-2.0*t)
   def from=float(state.get("from",previous))
   def next=from+(to-from)*eased
   state["value"]=next
   next
}

fn panel_motion_busy(dict state) bool { int(state.get("start",-1))>=0 }

fn slide_right(list rect,f64 sw,f64 fraction) list {
   "Slide a fixed-size right overlay through the framebuffer edge."
   def x=float(rect[0]),y=float(rect[1]),w=float(rect[2]),h=float(rect[3])
   [fraction>=1.0 ? x : float(int(x+(max(0.0,sw-x))*(1.0-clamp(fraction,0.0,1.0))+0.5)),y,w,h]
}

fn shell_layout(f64 sw,f64 sh,f64 rail_w,f64 top_h,f64 status_h=27.0,f64 fraction=1.0) dict {
   "Preserve the requested sidebar width unless it would squeeze the code area. Hidden bars reserve no space."
   def w=max(0.0,sw),h=max(0.0,sh)
   def top=clamp(top_h,0.0,max(0.0,h-1.0))
   def status=clamp(status_h,0.0,max(0.0,h-top-1.0))
   def body=h-top-status
   def maxrail=max(0.0,w-min(320.0,w*0.60))
   ;; Fractional widths are used while the sidebar slides into place.
   def full=rail_w<=1.0 || maxrail<48.0 ? 0.0 : min(rail_w,maxrail)
   def rail=fraction>=1.0 ? full : min(full,float(int(full*clamp(fraction,0.0,1.0)+0.5)))
   {"pad":0.0,"chrome_pad":6.0,"top":top,"rail_x":0.0,"rail_y":top,
      "rail_w":rail,"rail_full_w":full,"rail_draw_x":rail-full,"rail_h":body,"edit_x":rail,"edit_y":top,"edit_w":w-rail,
      "edit_h":body,"divider_x":rail,"status_y":h-status,"status_h":status,
      "dock_open":false}
}

fn dock_height(dict lay,f64 want_h,f64 fallback=0.0) f64 {
   def avail=max(0.0,float(lay.get("status_y",0.0))-float(lay.get("edit_y",0.0)))
   ;; Retain a body row in both panes, even on a short framebuffer.
   if avail<62.0 { return 0.0 }
   clamp(want_h>0.0 ? want_h : fallback,34.0,avail-28.0)
}

fn dock_layout(dict lay,bool open,f64 want_h=0.0,f64 fraction=1.0) dict {
   def full=open ? dock_height(lay,want_h,(float(lay.get("status_y",0.0))-float(lay.get("edit_y",0.0)))*0.30) : 0.0
   def height=fraction>=1.0 ? full : min(full,float(int(full*clamp(fraction,0.0,1.0)+0.5)))
   def status_y=float(lay.get("status_y",0.0)),ey=float(lay.get("edit_y",0.0))
   lay["dock_open"]=height>0.0
   lay["dock_x"]=float(lay.get("edit_x",0.0))
   lay["dock_y"]=status_y-height
   lay["dock_w"]=float(lay.get("edit_w",0.0))
   lay["dock_h"]=height
   lay["dock_full_h"]=full
   lay["edit_h"]=max(0.0,status_y-height-ey)
   lay
}

fn dock_resize_hit(dict lay,f64 x,f64 y,f64 slop=4.0) bool {
   if !bool(lay.get("dock_open",false)) { return false }
   def dx=float(lay.get("dock_x",0.0)),dy=float(lay.get("dock_y",0.0))
   x>=dx && x<dx+float(lay.get("dock_w",0.0)) && y>=dy-slop && y<dy+slop
}

fn _snap(f64 x) f64 { float(int(x+0.5)) }

fn tab_strip(f64 width,int count,int active,int previous,f64 minimum,f64 maximum,bool terminal=false,f64 scale=1.0) dict {
   "The width excludes the optional 24 px add target. Tab, arrow and add extents are shared by painting and picking."
   def w=max(0.0,width),n=max(0,count)
   def s=max(0.01,scale)
   def visible=geom.tab_capacity(w/s,n,minimum/s)
   def first=geom.tab_first(n,visible,int(clamp(float(active),0.0,float(max(0,n-1)))),previous)
   def tw=geom.tab_width(w/s,n,visible,maximum/s)*s
   def overflow=visible>0 && visible<n && w>=84.0*s
   def tab_end=overflow ? w-48.0*s : w
   mut list tabs=[]
   for i in range(visible) {
      def left=min(tab_end,_snap(float(i)*tw)),right=min(tab_end,_snap(float(i+1)*tw))
      tabs=__append(tabs, [first+i,left,right,right-left>=60.0*s ? right-22.0*s : right])
   }
   def add=overflow ? w : min(w,_snap(float(visible)*tw))
   {"first":first,"visible":visible,"tabs":tabs,"overflow":overflow,
      "arrow_x":max(0.0,w-48.0*s),"add_x":add,"add":terminal,"count":n,"scale":s}
}

fn tab_hit(dict strip,f64 x) dict {
   def first=int(strip["first"]),visible=int(strip["visible"]),count=int(strip["count"])
   def ax=float(strip["arrow_x"])
   def s=float(strip.get("scale",1.0))
   if bool(strip["overflow"]) && x>=ax && x<ax+48.0*s {
      def idx=x<ax+24.0*s ? first-1 : first+visible
      return idx>=0 && idx<count ? {"action":"select","idx":idx} : {"action":""}
   }
   for row in strip["tabs"] {
      if x>=float(row[1]) && x<float(row[2]) {
         return {"action":x>=float(row[3]) ? "close" : "select","idx":int(row[0])}
      }
   }
   def add=float(strip["add_x"])
   if bool(strip["add"]) && x>=add && x<add+24.0*s { return {"action":"new","idx":count} }
   {"action":""}
}

fn view_toolbar(f64 width, list actions, f64 last_width=0.0, f64 scale=1.0) dict {
   "One geometry for painting and picking, leaving room for the active tab."
   def w=max(0.0,width)
   def s=max(0.01,scale)
   def edge=min(32.0*s,max(0.0,(w-min(w,76.0*s))/float(max(1,actions.len))))
   def available=w-edge*float(actions.len)
   ;; A labelled final action collapses to its icon before crowding the tabs.
   def extra=max(0.0,last_width-edge)
   def left=actions.len>0 && available-extra>=240.0*s ? available-extra : available
   mut rows=[]
   for i in range(actions.len) {
      def x=left+float(i)*edge
      rows=__append(rows, [actions[i],x,i==actions.len-1 ? w : min(w,x+edge)])
   }
   {"rows":rows,"tab_w":max(0.0,left-12.0*s)}
}

fn preview_panes(dict lay,str mode,bool live=false) dict {
   if mode=="source" { return lay }
   def w=max(0.0,float(lay.get("edit_w",0.0))),h=max(0.0,float(lay.get("edit_h",0.0)))
   if w<=0.0 || h<=0.0 { return lay }
   def full=mode=="preview"
   def split=w>=665.0 || h<320.0
   def pw=full || !split ? w : float(int(w*(live ? 0.39 : 0.49)))
   def ph=full || split ? h : float(int(h*0.46))
   lay["md_x"]=float(lay["edit_x"])+w-pw
   lay["md_y"]=float(lay["edit_y"])+h-ph
   lay["md_w"]=pw
   lay["md_h"]=ph
   lay["preview_only"]=full
   if full { lay["edit_w"]=0.0 lay["edit_h"]=0.0 }
   elif split { lay["edit_w"]=w-pw }
   else { lay["edit_h"]=h-ph }
   lay
}

fn _wrap_controls(list items,f64 body_w,f64 s) list {
   def gap=6.0*s
   mut list rows=[],row=[]
   mut f64 used=0.0
   for item in items {
      def want=min(max(1.0,body_w),float(item[2])*s)
      if row.len>0 && used+gap+want>body_w {
         rows=rows.append(row)
         row=[]
         used=0.0
      }
      if row.len>0 { used+=gap }
      row=row.append([item[0],item[1],want])
      used+=want
   }
   if row.len>0 { rows=rows.append(row) }
   rows
}

fn find_rows(f64 body_w,bool replace_on,f64 scale=1.0) list {
   "Return rows of [action,label,min_width] controls. Wrap entire groups before splitting one."
   def s=max(0.5,scale)
   def options=[["regex","Regex",68.0],["case","Case",60.0],["word","Word",60.0],["replace","Replace",80.0]]
   def actions=replace_on ? [["prev","Prev",50.0],["next","Next",50.0],["all","Replace all",106.0],["close","Close",58.0]] : [["prev","Prev",50.0],["next","Next",50.0],["close","Close",58.0]]
   ;; extend mutates its first argument. Measure the combined row without
   ;; modifying either source group, as both are needed if wrapping.
   mut f64 need=float(options.len+actions.len-1)*6.0*s
   for item in options { need+=float(item[2])*s }
   for item in actions { need+=float(item[2])*s }
   if need<=body_w { return _wrap_controls(extend(options,actions),body_w,s) }
   extend(_wrap_controls(options,body_w,s),_wrap_controls(actions,body_w,s))
}

fn find_layout(f64 sw,f64 sh,f64 status_h,bool replace_on,f64 scale=1.0,f64 slide=0.0) list {
   "Fit the find overlay, including its wrapped controls, above the status bar."
   def s=max(0.5,scale)
   def w=min(780.0*s,max(0.0,sw-16.0))
   def rows=find_rows(max(1.0,w-16.0*s),replace_on,s)
   def h=(replace_on ? 72.0 : 42.0)*s+float(rows.len)*28.0*s
   def avail=max(0.0,sh-status_h)
   fit_rect(sw*0.5-w*0.5,avail-h-8.0,w,h,sw,avail,8.0,slide)
}

fn palette_rect(f64 sw,f64 sh,int matches,f64 header_h=44.0,f64 row_h=26.0,f64 detail_h=44.0,int max_rows=12,f64 slide=0.0) list {
   def w=min(680.0,min(max(250.0,sw-80.0),max(0.0,sw-16.0)))
   def top=min(max(12.0,sh*0.07),max(8.0,sh-8.0-header_h-detail_h-row_h-6.0))
   def available=max(0.0,sh-top-8.0-header_h-detail_h-6.0)
   def rows=min(max(0,matches),min(max_rows,int(available/max(1.0,row_h))))
   def h=header_h+detail_h+float(max(1,rows))*row_h+6.0
   def rect=fit_rect((sw-w)*0.5,top,w,h,sw,sh,8.0,slide)
   [rect[0],rect[1],rect[2],rect[3],rows]
}

fn which_key_rect(f64 sw,f64 sh,int total,f64 row_h=22.0,int max_rows=14,f64 slide=0.0) list {
   def w=min(660.0,min(max(260.0,sw*0.62),max(0.0,sw-16.0)))
   def cols=w>520.0 ? 2 : 1
   def lines=max(0,int((sh-66.0)/max(1.0,row_h)))
   def visible=min(max(0,total),min(max_rows,lines*cols))
   def h=50.0+float(int((visible+cols-1)/cols))*row_h
   def rect=fit_rect(10.0,sh-h-10.0,w,h,sw,sh,8.0,slide)
   [rect[0],rect[1],rect[2],rect[3],cols,visible]
}

fn completion_rect(f64 sw,f64 sh,f64 caret_x,f64 caret_y,f64 line_h,int count,f64 status_h=27.0) list {
   "Prefer below the caret, flip above it when needed, and draw only complete rows."
   def bottom=max(0.0,sh-status_h-8.0)
   def below=max(0.0,bottom-caret_y-line_h-4.0),above=max(0.0,caret_y-12.0)
   def down=below>=40.0+float(min(9,count))*26.0 || below>=above
   def rows=max(0,min(min(9,count),int(((down ? below : above)-40.0)/26.0)))
   def w=min(420.0,max(260.0,sw*0.42))
   def h=40.0+float(rows)*26.0
   def y=down ? caret_y+line_h+4.0 : caret_y-h-4.0
   def r=fit_rect(caret_x,y,w,h,sw,sh-status_h,8.0)
   [r[0],r[1],r[2],r[3],rows]
}

fn modeline_layout(f64 sw,f64 pad,f64 left_need,f64 middle_need,f64 cursor_need,f64 performance_need) dict {
   "Reserve cursor position first. Performance and transient feedback only use surplus space."
   def left=pad+8.0,right=max(left,sw-pad-8.0)
   def width=max(0.0,right-left)
   def cursor=min(max(0.0,cursor_need),width)
   def remaining=width-cursor
   def path=min(max(0.0,left_need),remaining*(width<500.0 ? 0.76 : 0.45))
   def perf=remaining-path>=performance_need+12.0 && width>=520.0 ? performance_need : 0.0
   def mid=max(0.0,min(middle_need,remaining-path-perf-24.0))
   {"left_x":left,"left_w":path,"mid_x":left+path+10.0,"mid_w":mid,
      "perf_x":right-cursor-perf-6.0,"perf_w":perf,"cursor_x":right-cursor,
      "cursor_w":cursor,"right_x":right}
}
