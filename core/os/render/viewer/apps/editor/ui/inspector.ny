;; Shared geometry and state policy for the editor inspector and quit dialog.
module core.os.render.viewer.apps.editor.ui.inspector(panel_rect,quit_rect,quit_buttons,hit,dirty_count,next_tab)
use core
use core.math (min,max)

fn panel_rect(f64 sw,f64 sh,f64 top) list {
   def w=min(550.0,max(1.0,sw-16.0))
   def y=min(max(8.0,top+8.0),max(8.0,sh-100.0))
   def h=min(650.0,max(1.0,sh-y-28.0))
   [max(0.0,sw-w-8.0),y,w,h]
}

fn quit_rect(f64 sw,f64 sh,bool dirty) list {
   def w=min(464.0,max(1.0,sw-16.0))
   def stacked=w<400.0 && dirty
   def h=min(stacked ? 252.0 : 186.0,max(1.0,sh-16.0))
   [(sw-w)*0.5,(sh-h)*0.5,w,h]
}

fn quit_buttons(list r,bool dirty) list {
   def x=float(r[0]),y=float(r[1]),w=float(r[2]),h=float(r[3])
   def stacked=w<400.0 && dirty
   def n=dirty ? 3 : 2
   def pad=min(16.0,w*0.04)
   def gap=6.0
   mut rows=[]
   if stacked {
      def bh=min(32.0,max(1.0,(h-100.0-2.0*gap)/3.0))
      def by=y+h-pad-3.0*bh-2.0*gap
      for i in range(n) { rows=rows.append([x+pad,by+float(i)*(bh+gap),w-2.0*pad,bh]) }
   } else {
      def bh=min(36.0,max(1.0,h*0.23))
      def bw=max(1.0,(w-2.0*pad-float(n-1)*gap)/float(n))
      for i in range(n) { rows=rows.append([x+pad+float(i)*(bw+gap),y+h-pad-bh,bw,bh]) }
   }
   rows
}

fn hit(list r,f64 x,f64 y) bool {
   r.len>=4 && x>=float(r[0]) && y>=float(r[1]) && x<float(r[0])+float(r[2]) && y<float(r[1])+float(r[3])
}

fn dirty_count(list buffers) int {
   mut int n=0
   for b in buffers { if bool(b.get("dirty",false)) { n+=1 } }
   n
}

fn next_tab(int tab,int direction) int { (int(max(0,min(1,tab)))+1)%2 }
