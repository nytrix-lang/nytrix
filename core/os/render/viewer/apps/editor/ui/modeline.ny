;; Modeline formatting and control geometry, independent of editor state and rendering.
module core.os.render.viewer.apps.editor.ui.modeline(relative_path,safe,utf8_clean,preview,fit,cells,navigation_specs,navigation_edge,sidebar_edge)
use core
use core.str as str
use core.math (max,min)
use core.os.path as ospath

fn relative_path(str path,str fallback,str project_root) str {
   if path.len <= 0 { return fallback }
   def root = ospath.normalize(project_root)
   def p = ospath.normalize(path)
   def prefix = root + ospath.sep()
   if str.startswith(p, prefix) { return str.str_slice(p, prefix.len, p.len) }
   p
}

fn safe(str text) str {
   "Keep valid UTF-8 while replacing controls and malformed sequences."
   if text.len <= 0 || str.ascii_all_printable(text) { return text }
   mut out = ""
   mut i = 0
   mut spaced = false
   while i < text.len {
      def c = load8(text, i) & 255
      if c >= 32 && c <= 126 {
         out = out + chr(c)
         spaced = false
         i += 1
      } elif c >= 128 {
         def w = str._utf8_seq_len(text, i, text.len)
         if w > 0 {
            out = out + str.str_slice(text, i, i + w)
            spaced = false
            i += w
         } else {
            out = out + "?"
            spaced = false
            i += 1
         }
      } else {
         if !spaced { out = out + " " }
         spaced = true
         i += 1
      }
   }
   out
}

fn utf8_clean(str text) bool {
   mut i = 0
   while i < text.len {
      def c = load8(text, i) & 255
      if c < 32 || c == 127 { return false }
      if c < 128 {
         i += 1
      } else {
         def w = str._utf8_seq_len(text, i, text.len)
         if w <= 0 { return false }
         i += w
      }
   }
   true
}

fn preview(str text,int limit) str {
   "Truncate by character cells, without cutting a UTF-8 sequence."
   if limit <= 0 { return "" }
   if str.ascii_all_printable(text) {
      if text.len <= limit { return text }
      if limit <= 3 { return str.str_slice(text, 0, min(limit, text.len)) }
      return str.str_slice(text, 0, min(text.len, limit - 3)) + "..."
   }
   if str.utf8_len(text) <= limit { return text }
   if limit <= 3 { return str.utf8_slice(text, 0, limit) }
   str.utf8_slice(text, 0, limit - 3) + "..."
}

fn fit(str text,f64 width,f64 advance) str {
   ;; A measured monospace advance avoids repeated graphics font measurement
   ;; and binary-search truncation on each frame.
   if width <= 0.0 { return "" }
   def f64 adv = float(max(1.0, advance))
   def int cells = int(max(0.0, width / adv - 0.5))
   preview(text,cells)
}

fn _width(str label,f64 advance) f64 {
   float(str.utf8_len(label))*advance+12.0
}

fn navigation_specs() list {
   ;; The sidebar belongs next to the document, not the opposite edge.
   ;; Terminal and bindings remain a compact right-hand group.
   ;; The last field is an icon, not text to be measured or truncated.
   [["sidebar","","","Toggle sidebar · Ctrl+B","muted","left",0,"view_files"],
      ["terminal","","","Toggle terminal · C-SPC t t","muted","right",0,"terminal"],
      ["help","","","Commands and keybindings · F1","muted","right",0,"info"]]
}

fn navigation_edge(f64 room,int count) f64 {
   if count<=0 { return 0.0 }
   ;; Leave room for the document and cursor before committing the group.
   ;; Below a usable hit-target width the whole group falls back to the tabs.
   def edge=min(28.0,float(int(max(0.0,room-min(96.0,room*0.42))/float(count))))
   edge>=22.0 ? edge : 0.0
}

fn sidebar_edge(f64 room,int count) f64 {
   def edge=navigation_edge(room,count)
   ;; At reduced widths move the secondary controls to the top toolbar,
   ;; but keep the primary sidebar target next to the document if possible.
   edge>0.0 ? edge : (room>=108.0 ? 24.0 : 0.0)
}

fn cells(f64 sw,f64 pad,f64 advance,list specs) list {
   "Responsive semantic modeline. Specs are [id, label, compact, tooltip, tone, side, priority, optional icon]. Returns [id, x, width, text, tooltip, tone, icon]."
   def adv=max(1.0,advance)
   def left=max(0.0,pad)
   def right=max(left,sw-pad)
   def room=max(0.0,right-left)
   if room<=0.0 { return [] }
   def widths=dict(16),labels=dict(16)
   mut f64 remain=room
   mut int navigation_count=0
   mut int max_prio=-1
   for spec in specs {
      if spec.len>=8 && to_str(spec[7])!="" { navigation_count+=1 }
      elif spec.len>=7 {
         def int p=int(spec[6])
         if p>=0 && p<10 && p>max_prio { max_prio=p }
      }
   }
   def edge=navigation_edge(room,navigation_count)
   for spec in specs {
      if spec.len<8 || to_str(spec[7])=="" { continue }
      def id=to_str(spec[0])
      def target=id=="sidebar" ? sidebar_edge(room,navigation_count) : edge
      if target<=0.0 { continue }
      widths[id]=target
      labels[id]=""
      remain-=target
   }
   ;; Position, document and discoverable keys are the stable anchor cells.
   ;; Reserve them before allocating optional context. Each cell has the same
   ;; horizontal padding, and the renderer uses these exact hit rectangles.
   for id in ["position","document","keys"] {
      for spec in specs {
         if spec[0]!=id { continue }
         def full=to_str(spec[1]),short=to_str(spec[2])
         def position_cap=widths.contains("sidebar") || edge>0.0 ? max(0.0,remain-min(48.0,remain*0.36)) : remain
         def cap=id=="position" ? min(position_cap,room*0.52) : (id=="document" ? min(remain,max(48.0,room*0.24)) : remain)
         if id=="keys" && room<190.0 { continue }
         def f64 full_w=_width(full,adv)
         def chosen=full_w<=cap ? full : short
         def f64 chosen_w=full_w<=cap ? full_w : _width(short,adv)
         ;; A clipped shortcut such as "C" is misleading. Keep the actual
         ;; shortcut intact or give the space back to the document.
         if id=="keys" && chosen_w>cap { continue }
         def w=min(cap,chosen_w)
         if w<adv+12.0 { continue }
         widths[id]=w
         labels[id]=chosen_w<=w ? chosen : fit(chosen,w-6.0,adv)
         remain-=w
      }
   }
   ;; Higher priority context (pending input, region, diagnostics) wins over
   ;; incidental metrics. Only complete optional cells are displayed.
   for priority in range(max_prio+1) {
      for spec in specs {
         if int(spec[6])!=priority { continue }
         def id=to_str(spec[0])
         if widths.contains(id) || id=="document" || id=="position" || id=="keys" { continue }
         def full=to_str(spec[1]),short=to_str(spec[2])
         if full=="" { continue }
         def cap=id=="message" ? min(remain,max(0.0,room*0.42)) : remain
         mut chosen=full
         mut f64 w=_width(full,adv)
         if w>cap {
            chosen=short
            w=_width(short,adv)
         }
         if id=="message" && cap>=adv*10.0+12.0 && w>cap {
            w=cap
            chosen=fit(chosen,w-10.0,adv)
         }
         if chosen=="" || w>cap { continue }
         widths[id]=w
         labels[id]=chosen
         remain-=w
      }
   }
   ;; Prefer the complete relative path when there is surplus space.
   for spec in specs {
      if spec[0]!="document" || !widths.contains("document") { continue }
      def full=to_str(spec[1]),short=to_str(spec[2])
      def old=float(widths["document"])
      def cap=min(room*0.44,old+remain)
      def f64 full_w=_width(full,adv)
      def text=full_w<=cap ? full : short
      def f64 text_w=full_w<=cap ? full_w : _width(short,adv)
      def w=max(old,min(cap,text_w))
      widths["document"]=w
      labels["document"]=text_w<=w ? text : fit(text,w-6.0,adv)
      remain-=w-old
   }
   mut f64 left_x=left,right_x=right
   mut out=[]
   ;; Leading icon targets are pinned before metadata regardless of the
   ;; caller's spec order. Right-side icons remain contiguous at the edge.
   for spec in specs {
      def id=to_str(spec[0])
      if spec[5]!="left" || !widths.contains(id) || spec.len<8 || to_str(spec[7])=="" { continue }
      def w=float(widths[id])
      out=__append(out, [id,left_x,w,"",spec[3],spec[4],spec[7]])
      left_x+=w
   }
   for spec in specs {
      def id=to_str(spec[0])
      if spec[5]!="left" || !widths.contains(id) || (spec.len>=8 && to_str(spec[7])!="") { continue }
      def w=float(widths[id])
      out=__append(out, [id,left_x,w,to_str(labels[id]),spec[3],spec[4],spec.len>=8 ? spec[7] : ""])
      left_x+=w
   }
   mut int i=specs.len-1
   while i>=0 {
      def any spec=specs.get(i,[])
      def id=to_str(spec.get(0,""))
      if spec.get(5,"")=="right" && widths.contains(id) {
         def w=float(widths[id])
         right_x-=w
         out=__append(out, [id,right_x,w,to_str(labels[id]),spec.get(3,""),spec.get(4,""),spec.get(7,"")])
      }
      i-=1
   }
   out
}
