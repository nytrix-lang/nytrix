;; The keypad on a locked door (world/doors.ny lock 2). Use at the door
;; opens it; play holds still while it is up, as with the pause menu.
;; Digits come from the number row or the keypad, Backspace erases, Esc
;; closes. On a pad the d-pad turns a dial, A enters its digit, B erases
;; and Start closes. The fourth digit submits: `press` then returns
;; ["try", code] and the runtime asks the door; a wrong code clears the
;; display and shows "Wrong code" for a moment.
module core.os.render.viewer.engine.ui.keypad(is_open,open,shut,press,wrong,draw)
use core
use core.os.render as gfx
use core.os.render.viewer.interface.toolkit.gui as gui
use core.os.render.window.consts as key

mut bool visible=false
mut str entered=""
mut int dial=0
mut int miss=0

fn is_open() bool { visible }

fn open() { visible=true entered="" dial=0 miss=0 }

fn shut() { visible=false entered="" }

fn wrong() {
   "The door refused the code: clear the display and say so."
   entered=""
   miss=40
}

fn _digit(int code) int {
   if code>=key.KEY_0 && code<=key.KEY_9 { return code-key.KEY_0 }
   if code>=key.KEY_KP_0 && code<=key.KEY_KP_9 { return code-key.KEY_KP_0 }
   -1
}

fn _add(int n) list {
   if entered.len>=4 { return ["","",0.0] }
   entered=entered+to_str(n)
   miss=0
   if entered.len==4 { return ["try",entered,0.0] }
   ["","",0.0]
}

fn press(int code) list {
   "A key while open: [\"try\", code] on the fourth digit, [\"close\"] on Esc, else empty."
   if !visible { return ["","",0.0] }
   def int n=_digit(code)
   if n>=0 { return _add(n) }
   if code==key.KEY_ESCAPE { shut() return ["close","",0.0] }
   if code==key.KEY_BACKSPACE {
      if entered.len>0 { entered=entered[0:entered.len-1] }
      return ["","",0.0]
   }
   if code==key.KEY_UP || code==key.KEY_RIGHT { dial=(dial+1)%10 return ["","",0.0] }
   if code==key.KEY_DOWN || code==key.KEY_LEFT { dial=(dial+9)%10 return ["","",0.0] }
   if code==key.KEY_ENTER || code==key.KEY_KP_ENTER || code==key.KEY_SPACE { return _add(dial) }
   ["","",0.0]
}

fn draw(any font,any title,f64 width,f64 height) {
   "The keypad card: four digit cells, the dial in the next free one."
   if !visible || width<160.0 || height<140.0 { return }
   if miss>0 { miss-=1 }
   def int ink=gui.theme_color_u32("text"),dim=gui.theme_color_u32("text_dim"),accent=gui.theme_color_u32("accent")
   def f64 text=gfx.font_line_height(int(font)),u=text/18.0
   def f64 w=low(360.0*u,width-32.0),h=low(230.0*u,height-24.0)
   def f64 x=(width-w)*0.5,y=(height-h)*0.5
   gfx.draw_rect(0.0,0.0,width,height,gui.theme_color_u32("bg_canvas",0.45))
   gfx.draw_rect_rounded_sdf(x-1.0,y-1.0,w+2.0,h+2.0,10.0*u,gui.theme_color_u32("border"))
   gfx.draw_rect_rounded_sdf(x,y,w,h,10.0*u,gui.theme_color_u32("popup",1.0))
   _=gfx.draw_text_runs_flat_colors(int(title),["Keypad",x+20.0*u,y+13.0*u,ink])
   def f64 cell=54.0*u,gap=12.0*u
   def f64 cx=x+(w-4.0*cell-3.0*gap)*0.5,cy=y+62.0*u
   mut list runs=[]
   for i in range(4) {
      def f64 px=cx+float(i)*(cell+gap)
      def bool next=i==entered.len
      gfx.draw_rect_rounded_sdf(px,cy,cell,cell,6.0*u,gui.theme_color_u32(next ? "surface_active" : "surface"))
      mut str s=""
      mut int c=ink
      if i<entered.len { s=entered[i:i+1] } elif next { s=to_str(dial) c=dim }
      if s!="" {
         def f64 tw=float(gfx.measure_text_fast(title,s)[0])
         _=gfx.draw_text_runs_flat_colors(int(title),[s,px+(cell-tw)*0.5,cy+(cell-text*1.3)*0.5,c])
      }
   }
   def str note=miss>0 ? "Wrong code" : "Type the code"
   runs=runs.append(note).append(x+20.0*u).append(cy+cell+16.0*u).append(miss>0 ? gui.theme_color_u32("danger") : ink)
   runs=runs.append("Pad: d-pad dial, A enter, B erase").append(x+20.0*u).append(y+h-52.0*u).append(dim)
   runs=runs.append("Backspace  erase    Esc  close").append(x+20.0*u).append(y+h-30.0*u).append(dim)
   _=gfx.draw_text_runs_flat_colors(int(font),runs)
}
