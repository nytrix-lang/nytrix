;; Ableton-style clip selection shared by the Session grid and the Arrangement.
;; A cell is [lane, slot]: the slot is a pattern bank in Session and a bar in
;; Arrangement (whose bank is shared by every track). The focused cell is
;; always part of the selection; any other focus change collapses it. Every
;; edit goes through session operations, so one action is one undo step.
module core.os.render.viewer.apps.daw.selection(mode,primary,cells,has,holds,total,occupied,bank_of,click,select_rect,select_all,collapse,step,extend,copy_cells,cut_cells,paste_cells,clear_cells,duplicate_cells,move_plan,move_cells,nudge,marquee,marquee_frame)
use core
use core.os.render.window.consts as key
use core.os.render.viewer.interface.toolkit.gui as gui
use core.os.render.viewer.apps.daw.session as session
use core.os.sound.daw.timeline as tl

fn mode(dict s) str { s.get("session_mode",false) ? "session" : "arrange" }

fn _slots(dict s) int { s.get("session_mode",false) ? tl.PATTERNS : s["doc"]["bars"].len }

fn _lo(int a,int b) int { a<b ? a : b }

fn _hi(int a,int b) int { a>b ? a : b }

fn _valid(dict s,list c) bool {
   c.len==2 && int(c[0])>=0 && int(c[0])<tl.TRACKS && int(c[1])>=0 && int(c[1])<_slots(s)
}

fn _same(list a,list b) bool { int(a[0])==int(b[0]) && int(a[1])==int(b[1]) }

fn has(list chosen,list c) bool {
   for x in chosen { if _same(x,c) { return true } }
   false
}

fn primary(dict s) list {
   def int lane=int(s["track"])
   s.get("session_mode",false) ? [lane,session.selected_clip(s,lane)] : [lane,int(s["bar"])]
}

fn cells(dict s) list {
   "Selected cells. The focused cell is first-class; a stale set collapses to it."
   def list p=primary(s)
   def dict sel=s.get("clip_sel",{})
   if sel.get("mode","")!=mode(s) { return [p] }
   def list stored=sel.get("cells",[])
   if !has(stored,p) { return [p] }
   mut list out=[]
   for c in stored {
      if _valid(s,c) && !has(out,c) { out=out.append([int(c[0]),int(c[1])]) }
   }
   out
}

fn holds(dict s,int lane,int slot) bool { has(cells(s),[lane,slot]) }

fn total(dict s) int { cells(s).len }

fn occupied(dict t,int bank) bool {
   "Notes, legacy steps or commands anywhere in the bank, including past a short bar."
   if tl.note_events(t,bank).len>0 { return true }
   def notes=t["patterns"][bank],commands=t["commands"]
   for i in range(tl.STEPS) {
      if notes[i]!=0 || commands[bank*tl.STEPS+i]!=0 { return true }
   }
   false
}

fn _bank(dict s,int slot) int {
   s.get("session_mode",false) ? slot : int(s["doc"]["bars"][slot][0])
}

fn bank_of(dict s,list c) int {
   ;; The focused cell keeps the editor's bank (an explicit Clips choice).
   if _same(c,primary(s)) { return session.active_clip(s) }
   _bank(s,int(c[1]))
}

fn _store(dict s,list chosen,list anchor,list end=[]) {
   s["clip_sel"]={"mode":mode(s),"cells":chosen,"anchor":anchor,"end":end.len==2 ? end : anchor}
}

fn _anchor(dict s,str field) list {
   def dict sel=s.get("clip_sel",{})
   def list a=sel.get(field,[])
   if sel.get("mode","")==mode(s) && cells(s).len>1 && is_list(a) && _valid(s,a) { return a }
   primary(s)
}

fn _focus(dict s,int lane,int slot) {
   if s.get("session_mode",false) { _=session.select_clip(s,lane,slot) }
   else {
      session.select_bar(s,slot)
      _=session.select_track(s,lane)
   }
}

fn select_rect(dict s,list a,list b) {
   "Select every cell between two corners; the top-left cell takes focus (paste origin)."
   if !_valid(s,a) || !_valid(s,b) { return }
   def int l0=_lo(int(a[0]),int(b[0])),l1=_hi(int(a[0]),int(b[0]))
   def int s0=_lo(int(a[1]),int(b[1])),s1=_hi(int(a[1]),int(b[1]))
   mut list chosen=[]
   for lane in range(l0,l1+1) {
      for slot in range(s0,s1+1) { chosen=chosen.append([lane,slot]) }
   }
   _focus(s,l0,s0)
   _store(s,chosen,[int(a[0]),int(a[1])],[int(b[0]),int(b[1])])
}

fn click(dict s,int lane,int slot,int mods=0) {
   "Click selects one cell, Ctrl toggles a cell, Shift extends from the anchor."
   s["notes_focus"]=false
   def list c=[lane,slot]
   if !_valid(s,c) { return }
   def list current=cells(s)
   if (mods&key.MOD_SHIFT)!=0 {
      select_rect(s,_anchor(s,"anchor"),c)
      return
   }
   if (mods&key.MOD_CONTROL)!=0 {
      if has(current,c) {
         if current.len==1 { return }
         mut list rest=[]
         for x in current { if !_same(x,c) { rest=rest.append(x) } }
         def list last=rest[rest.len-1]
         _focus(s,int(last[0]),int(last[1]))
         _store(s,rest,last)
      } else {
         _focus(s,lane,slot)
         _store(s,current.append(c),c)
      }
      return
   }
   _focus(s,lane,slot)
   _store(s,[c],c)
}

fn select_all(dict s) {
   "Ctrl A: every cell with material in the focused view (or all cells when empty)."
   def tracks=s["doc"]["tracks"]
   def int n=_slots(s)
   mut list chosen=[]
   for lane in range(tl.TRACKS) {
      for slot in range(n) {
         if occupied(tracks[lane],_bank(s,slot)) { chosen=chosen.append([lane,slot]) }
      }
   }
   if chosen.len==0 { select_rect(s,[0,0],[tl.TRACKS-1,n-1]) return }
   def list p=primary(s)
   if !has(chosen,p) {
      def list first=chosen[0]
      _focus(s,int(first[0]),int(first[1]))
   }
   _store(s,chosen,primary(s))
   s["message"]="Selected "+to_str(chosen.len)+" clips"
}

fn collapse(dict s) {
   def list p=primary(s)
   _store(s,[p],p)
}

fn _clamped(dict s,list c,int dl,int ds) list {
   [_lo(tl.TRACKS-1,_hi(0,int(c[0])+dl)),_lo(_slots(s)-1,_hi(0,int(c[1])+ds))]
}

fn step(dict s,int dl,int ds) {
   "Arrow keys: move the focus to a neighbouring cell."
   def list c=_clamped(s,primary(s),dl,ds)
   _focus(s,int(c[0]),int(c[1]))
   _store(s,[c],c)
}

fn extend(dict s,int dl,int ds) {
   "Shift arrows: grow or shrink the rectangle from the anchor."
   def list a=_anchor(s,"anchor")
   select_rect(s,a,_clamped(s,_anchor(s,"end"),dl,ds))
}

fn _empty() list {
   mut list zero=[]
   for i in range(tl.STEPS) { zero=zero.append(0) }
   [zero,slice(zero,0,tl.STEPS),[]]
}

fn _plural(int n) str { n==1 ? "1 clip" : to_str(n)+" clips" }

fn copy_cells(dict s) bool {
   def list chosen=cells(s)
   if chosen.len==1 { return session.clip_action(s,int(chosen[0][0]),bank_of(s,chosen[0]),"copy") }
   mut int l0=tl.TRACKS,s0=_slots(s)
   for c in chosen { l0=_lo(l0,int(c[0])) s0=_lo(s0,int(c[1])) }
   mut list items=[]
   for c in chosen {
      def list block=tl.clip_block(s["doc"]["tracks"][int(c[0])],bank_of(s,c))
      if block.len!=3 { return false }
      items=items.append([int(c[0])-l0,int(c[1])-s0,block])
   }
   s["clip_board"]=items[0][2] s["clip_boards"]=items
   s["message"]="Copied "+_plural(items.len)
   true
}

fn _banks(dict s,list chosen) list {
   mut list out=[]
   for c in chosen {
      def list b=[int(c[0]),bank_of(s,c)]
      if !has(out,b) { out=out.append(b) }
   }
   out
}

fn clear_cells(dict s) bool {
   def list chosen=cells(s)
   if chosen.len==1 { return session.clip_action(s,int(chosen[0][0]),bank_of(s,chosen[0]),"clear") }
   def list empty=_empty()
   for b in _banks(s,chosen) {
      if !session.set_clip_block(s,int(b[0]),int(b[1]),empty) { return false }
   }
   s["message"]="Cleared "+_plural(chosen.len)
   true
}

fn cut_cells(dict s) bool {
   def list chosen=cells(s)
   if chosen.len==1 { return session.clip_action(s,int(chosen[0][0]),bank_of(s,chosen[0]),"cut") }
   if !copy_cells(s) || !clear_cells(s) { return false }
   s["message"]="Cut "+_plural(chosen.len)
   true
}

fn paste_cells(dict s) bool {
   "Paste at the focused cell, keeping the copied clips' relative layout."
   def list items=s.get("clip_boards",[])
   def list p=primary(s)
   if items.len<2 { return session.clip_action(s,int(p[0]),bank_of(s,p),"paste") }
   mut list placed=[]
   for item in items {
      def list c=[int(p[0])+int(item[0]),int(p[1])+int(item[1])]
      if !_valid(s,c) { continue }
      if session.set_clip_block(s,int(c[0]),bank_of(s,c),item[2]) { placed=placed.append(c) }
   }
   if placed.len==0 { s["message"]="No room to paste here" return false }
   if !has(placed,p) { _focus(s,int(placed[0][0]),int(placed[0][1])) }
   _store(s,placed,primary(s))
   s["message"]="Pasted "+_plural(placed.len)+(placed.len<items.len ? " ("+to_str(items.len-placed.len)+" outside the grid)" : "")
   true
}

fn duplicate_cells(dict s) bool {
   "Ctrl D. Session: each clip into the next free slot of its track. Arrangement: the selected bars after themselves."
   def list chosen=cells(s)
   def list p=primary(s)
   if !s.get("session_mode",false) {
      mut int first=_slots(s),last= -1
      for c in chosen { first=_lo(first,int(c[1])) last=_hi(last,int(c[1])) }
      def int n=last-first+1
      if !session.duplicate_bars(s,first,last) { return false }
      mut list moved=[]
      for c in chosen { moved=moved.append([int(c[0]),int(c[1])+n]) }
      _store(s,moved,primary(s))
      return true
   }
   def tracks=s["doc"]["tracks"]
   mut list taken=[]
   mut list pairs=[]
   for c in chosen {
      def int lane=int(c[0]),bank=int(c[1])
      if !occupied(tracks[lane],bank) { continue }
      mut int dest= -1
      for k in range(1,tl.PATTERNS) {
         def int b=(bank+k)%tl.PATTERNS
         if !occupied(tracks[lane],b) && !has(taken,[lane,b]) { dest=b break }
      }
      if dest<0 { continue }
      taken=taken.append([lane,dest])
      pairs=pairs.append([lane,bank,dest,tl.clip_block(tracks[lane],bank)])
   }
   if pairs.len==0 {
      s["message"]=chosen.len==1 && !occupied(tracks[int(p[0])],int(p[1])) ? "Nothing to duplicate" : "No empty clip slot in this track"
      return false
   }
   for item in pairs {
      if !session.set_clip_block(s,int(item[0]),int(item[2]),item[3]) { return false }
   }
   _focus(s,int(taken[0][0]),int(taken[0][1]))
   _store(s,taken,primary(s))
   s["message"]="Duplicated "+_plural(taken.len)
   true
}

fn move_plan(dict s,list group,int dl,int ds,bool copy) dict {
   "Validate a move or copy of cells by an offset. No project mutation."
   def dict no={"ok":false,"why":"","pairs":[],"cells":[],"linked":0}
   if dl==0 && ds==0 { no["why"]="Same place" return no }
   def tracks=s["doc"]["tracks"]
   mut list pairs=[]
   mut list dests=[]
   for c in group {
      def list d=[int(c[0])+dl,int(c[1])+ds]
      if !_valid(s,d) { no["why"]="Outside the grid" return no }
      dests=dests.append(d)
      def int sb=bank_of(s,c),db=bank_of(s,d)
      if int(c[0])==int(d[0]) && sb==db { continue }
      def list pair=[int(c[0]),sb,int(d[0]),db]
      mut bool seen=false
      for q in pairs {
         if int(q[2])==int(pair[2]) && int(q[3])==int(pair[3]) {
            if int(q[0])!=int(pair[0]) || int(q[1])!=int(pair[1]) { no["why"]="Clips overlap at the destination" return no }
            seen=true
         }
      }
      if !seen { pairs=pairs.append(pair) }
   }
   if pairs.len==0 { no["why"]="Linked bars already share this pattern" return no }
   for q in pairs {
      mut bool vacated=false
      if !copy {
         for r in pairs { if int(r[0])==int(q[2]) && int(r[1])==int(q[3]) { vacated=true } }
      }
      if !vacated && occupied(tracks[int(q[2])],int(q[3])) { no["why"]="Pattern occupied" return no }
   }
   ;; Arrangement banks are linked: moving a pattern also empties the other
   ;; bars that play it. Report them so the drop label can say so.
   mut int linked=0
   if !copy && !s.get("session_mode",false) {
      def list bars=s["doc"]["bars"]
      for q in pairs {
         for i in range(bars.len) {
            if int(bars[i][0])==int(q[1]) && !has(group,[int(q[0]),i]) { linked+=1 }
         }
      }
   }
   {"ok":true,"why":"","pairs":pairs,"cells":dests,"linked":linked}
}

fn move_cells(dict s,list group,int dl,int ds,bool copy,bool follow=true) bool {
   "Move (or copy) whole clips by an offset in one transaction."
   def dict plan=move_plan(s,group,dl,ds,copy)
   if !plan["ok"] { s["message"]=plan["why"] return false }
   def tracks=s["doc"]["tracks"]
   def list pairs=plan["pairs"]
   mut list blocks=[]
   for q in pairs { blocks=blocks.append(tl.clip_block(tracks[int(q[0])],int(q[1]))) }
   if !copy {
      def list empty=_empty()
      for q in pairs { if !session.set_clip_block(s,int(q[0]),int(q[1]),empty) { return false } }
   }
   for i in range(pairs.len) {
      def list q=pairs[i]
      if !session.set_clip_block(s,int(q[2]),int(q[3]),blocks[i]) { return false }
   }
   if follow {
      def list p=primary(s)
      def list dests=plan["cells"]
      def list lead=has(group,p) ? [int(p[0])+dl,int(p[1])+ds] : dests[0]
      _focus(s,int(lead[0]),int(lead[1]))
      _store(s,dests,primary(s))
   }
   s["message"]=(copy ? "Copied " : "Moved ")+_plural(pairs.len)
   true
}

fn nudge(dict s,int dl,int ds) bool {
   "Alt arrows: move the selected clips one cell."
   move_cells(s,cells(s),dl,ds,false,true)
}

fn marquee_frame(dict s) {
   if !gui.mouse_down() { s["clip_marquee"]=[] }
}

fn marquee(dict s,int lane,int slot,list rect,bool filled) {
   "Press an empty cell and drag across others to rubber-band select."
   if !gui.mouse_down() { return }
   def list m=s.get("clip_marquee",[])
   if m.len!=5 {
      if !filled && gui.last_item_id()!="" && gui.active_id()==gui.last_item_id() {
         s["clip_marquee"]=[mode(s),lane,slot,lane,slot]
      }
      return
   }
   if m[0]!=mode(s) || (int(m[3])==lane && int(m[4])==slot) { return }
   def list xy=gui.mouse_xy()
   def f64 x=float(xy[0]),y=float(xy[1])
   if x<float(rect[0]) || y<float(rect[1]) || x>=float(rect[0])+float(rect[2]) || y>=float(rect[1])+float(rect[3]) { return }
   s["clip_marquee"]=[m[0],m[1],m[2],lane,slot]
   select_rect(s,[int(m[1]),int(m[2])],[lane,slot])
}
