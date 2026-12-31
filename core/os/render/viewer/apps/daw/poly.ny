;; Studio Arrangement and Session polyphonic piano editing. Legacy cells are read alongside the
;; additive note events and are promoted only when an edit actually changes them.
module core.os.render.viewer.apps.daw.poly(audition,audition_stop,cancel,prepare,navigate,event,tools,note_fields,pitch_bounds,draw_notes,draw_velocity)
use core
use core.math (min,max)
use core.os.sound.daw.timeline as tl
use core.os.render.viewer.apps.daw.session as session
use core.os.render.viewer.apps.daw.tracker as tracker
use core.os.render.viewer.apps.daw.design as design
use core.os.render.viewer.apps.daw.graph as graph
use core.os.render.viewer.apps.daw.actions as actions
use core.os.render.viewer.interface.toolkit.gui as gui
use core.os.render.window.consts as key

fn _clamp(int x,int lo,int hi) int { x<lo ? lo : (x>hi ? hi : x) }

fn _count(list ctx) int { _clamp(int(ctx[2]),1,tl.STEPS) }

fn _same(list a,list b) bool {
   if a.len!=b.len { return false }
   for i in range(a.len) { if int(a[i])!=int(b[i]) { return false } }
   true
}

;; A displayed note carries [event index (-1 for legacy), start, pitch,
;; length, velocity, original legacy pitch, original legacy command].
;; The editor only selects onsets inside the active bar. Read the entire
;; bank when committing so shared patterns retain their unseen events and
;; visible notes keep their original, potentially longer, durations.
fn _notes(dict s,list ctx,bool full=false) list {
   def t=s["doc"]["tracks"][int(ctx[0])]
   def int clip=int(ctx[1])
   mut list out=[]
   def int count=full ? tl.STEPS : _count(ctx)
   for step in range(count) {
      def int raw=int(t["patterns"][clip][step])
      if raw<1 { continue }
      def int cmd=int(t["commands"][clip*tl.STEPS+step])
      def int pitch=_clamp(raw+(cmd>=768 ? cmd-816 : 0),1,127)
      def int length=cmd>=513 && cmd<=712 ? _clamp((cmd-512+50)/100,1,2) : (t["patch"]==5 ? 6 : (t["patch"]==7 ? 3 : 1))
      def int velocity=cmd>=256 && cmd<=356 ? (cmd-256)*127/100 : 127
      out=out.append([-1,step,pitch,_clamp(length,1,tl.STEPS-step),velocity,raw,cmd])
   }
   def list extra=tl.note_events(t,clip)
   for i in range(extra.len) {
      def n=extra[i]
      if int(n[0])>=count { continue }
      out=out.append([i,int(n[0]),int(n[1]),int(n[2]),int(n[3]),0,0])
   }
   out
}

fn _contains(list notes,list row) bool {
   for n in notes { if _same(n,row) { return true } }
   false
}

fn _event(list row) list { [int(row[1]),int(row[2]),int(row[3]),_clamp(int(row[4]),1,127)] }

fn _find(list notes,int step,int pitch) list {
   mut list found=[]
   for n in notes {
      if int(n[2])==pitch && step>=int(n[1]) && step<int(n[1])+int(n[3]) { found=n }
   }
   found
}

fn _selection(dict s,list ctx,list rows,int step,int pitch) {
   s["poly_selected"]=rows
   s["cursor"]=_clamp(step,0,_count(ctx)-1)+1 s["width"]=1
   s["note"]=_clamp(pitch,1,127)
}

;; Audible preview: one short note on the edited track while the pointer
;; holds a note or key (or until the next key release). Never while
;; recording, so a preview cannot be captured into the clip.
fn audition(dict s,int pitch,int velocity=100) {
   audition_stop(s)
   if !s.get("piano_preview",true) || pitch<1 || pitch>127 { return }
   if int(s.get("arm",-1))>=0 && s.get("playing",false) { return }
   s["piano_audition"]=pitch s["piano_auditioned"]=pitch
   _=session.perform(s,"piano_audition",pitch,_clamp(velocity,1,127),false)
}

fn audition_stop(dict s) {
   if int(s.get("piano_audition",0))>0 { _=session.perform(s,"piano_audition",0,0) }
   s["piano_audition"]=0
}

fn cancel(dict s) {
   audition_stop(s)
   s["poly_context"]=[] s["poly_selected"]=[]
   s["poly_drag"]=[] s["poly_preview"]=[]
   s["poly_marquee"]=[]
   s["poly_velocity_hits"]=[]
}

fn prepare(dict s,list ctx) list {
   def list notes=_notes(s,ctx)
   if !_same(s.get("poly_context",[]),ctx) {
      cancel(s)
      s["poly_context"]=ctx
      def int step=_clamp(int(s.get("cursor",1))-1,0,_count(ctx)-1)
      mut list chosen=_find(notes,step,int(s.get("note",60)))
      if chosen.len==0 {
         for n in notes { if int(n[1])==step { chosen=n break } }
      }
      if chosen.len>0 { _selection(s,ctx,[chosen],step,int(chosen[2])) }
      else { s["cursor"]=step+1 }
      s["piano_reveal"]=true
   } else {
      mut list kept=[]
      for n in s.get("poly_selected",[]) {
         if _contains(notes,n) { kept=kept.append(n) }
      }
      s["poly_selected"]=kept
   }
   notes
}

fn navigate(dict s,list ctx,int step) {
   def list notes=_notes(s,ctx)
   def int dst=_clamp(step,0,_count(ctx)-1)
   def int pitch=_clamp(int(s.get("note",60)),1,127)
   def list found=_find(notes,dst,pitch)
   _selection(s,ctx,found.len>0 ? [found] : [],dst,pitch)
   s["piano_reveal"]=true
}

fn pitch_bounds(list notes,int fallback) list {
   mut int low=127,high=1
   for n in notes {
      def int pitch=int(n[2])
      if pitch<low { low=pitch }
      if pitch>high { high=pitch }
   }
   notes.len==0 ? [fallback,fallback] : [low,high]
}

fn _copy(list rows) list {
   mut list out=[]
   for row in rows { out=out.append(_event(row)) }
   out
}

fn _unchanged(list rows,list events) bool {
   if rows.len!=events.len { return false }
   for i in range(rows.len) { if !_same(_event(rows[i]),events[i]) { return false } }
   true
}

fn _commit(dict s,list ctx,list removed,list added) bool {
   def list notes=_notes(s,ctx,true)
   def int lane=int(ctx[0]),clip=int(ctx[1]),count=_count(ctx)
   for row in removed {
      if int(row[1])>=count || !_contains(notes,row) { s["message"]="The note changed during editing" return false }
   }
   if _unchanged(removed,added) { return true }
   for n in added {
      if int(n[0])<0 || int(n[0])>=count { return false }
   }
   if removed.len==1 && int(removed[0][0])<0 && added.len==1 {
      if !session.convert_legacy_note(s,lane,clip,int(removed[0][1]),added[0]) { return false }
   } else {
      ;; Replace a mixed selection atomically, so converting a legacy
      ;; onset does not temporarily consume an extra slot in a full chord.
      mut list extras=[]
      for row in notes {
         if int(row[0])>=0 && !_contains(removed,row) { extras=extras.append(_event(row)) }
      }
      for n in added { extras=extras.append(n) }
      mut bool legacy=false
      for row in removed { if int(row[0])<0 { legacy=true break } }
      if legacy {
         def list block=tl.clip_block(s["doc"]["tracks"][lane],clip)
         if block.len!=3 { return false }
         for row in removed {
            if int(row[0])<0 { block[0][int(row[1])]=0 }
         }
         block[2]=extras
         if !session.set_clip_block(s,lane,clip,block) {
            s["message"]="Invalid notes or more than 16 onsets at a step"
            return false
         }
      } elif !session.set_notes(s,lane,clip,extras) { return false }
   }
   mut list selected=[]
   def fresh=_notes(s,ctx)
   for n in added {
      for row in fresh {
         if int(row[0])>=0 && _same(_event(row),n) && !_contains(selected,row) {
            selected=selected.append(row)
            break
         }
      }
   }
   s["poly_selected"]=selected
   if selected.len>0 {
      def n=selected[0]
      _selection(s,ctx,selected,int(n[1]),int(n[2]))
      s["piano_reveal"]=true
   }
   true
}

fn _transform(list ctx,list rows,int dx,int dy,int dl,int velocity=-1) list {
   def int count=_count(ctx)
   mut int lx= -count,hx=count,ly= -127,hy=127,ll= -tl.STEPS,hl=tl.STEPS
   for n in rows {
      def int start=int(n[1]),pitch=int(n[2]),length=int(n[3])
      ;; Existing notes may extend beyond this bar into the shared bank.
      ;; Pitch/velocity edits keep that tail. Moving/lengthening cannot
      ;; extend it further; explicit shortening remains possible.
      def int room=count-start-length
      def int right=room<0 ? 0 : room
      if -start>lx { lx= -start }
      if right<hx { hx=right }
      if 1-pitch>ly { ly=1-pitch }
      if 127-pitch<hy { hy=127-pitch }
      if 1-length>ll { ll=1-length }
      if right<hl { hl=right }
   }
   def int sx=_clamp(dx,lx,hx),sy=_clamp(dy,ly,hy)
   def int sl=_clamp(dl,ll,hl)
   mut list out=[]
   for n in rows {
      def int start=int(n[1])+sx
      out=out.append([start,int(n[2])+sy,_clamp(int(n[3])+sl,1,tl.STEPS-start),velocity<0 ? _clamp(int(n[4]),1,127) : velocity])
   }
   out
}

fn _paste(dict s,list ctx,list events,int step) bool {
   if events.len==0 { return true }
   mut int first=tl.STEPS
   def int count=_count(ctx)
   for n in events { if int(n[0])<first { first=int(n[0]) } }
   mut list out=[]
   for n in events {
      def int start=step+int(n[0])-first
      if start<0 || start+int(n[2])>count { s["message"]="Notes do not fit in the active step range" return true }
      out=out.append([start,int(n[1]),int(n[2]),int(n[3])])
   }
   _=_commit(s,ctx,[],out)
   true
}

fn _key(dict s,dict data,list ctx) bool {
   def int k=int(data.get("key",0)),mods=int(data.get("mods",data.get("mod",0)))
   def bool ctrl=(mods&key.MOD_CONTROL)!=0,shift=(mods&key.MOD_SHIFT)!=0,alt=(mods&key.MOD_ALT)!=0
   if s.get("poly_drag",[]).len>0 {
      if k==key.KEY_ESCAPE { s["poly_drag"]=[] s["poly_preview"]=[] s["poly_marquee"]=[] return true }
      if ctrl && (k==key.KEY_Z || k==key.KEY_Y) { s["poly_drag"]=[] s["poly_preview"]=[] s["poly_marquee"]=[] }
      return false
   }
   def list notes=prepare(s,ctx)
   def list rows=s.get("poly_selected",[])
   def int step=_clamp(int(s.get("cursor",1))-1,0,_count(ctx)-1)
   def int pitch=_clamp(int(s.get("note",60)),1,127)
   if k==key.KEY_ESCAPE && !ctrl {
      s["poly_selected"]=[]
      return true
   }
   if ctrl {
      if k==key.KEY_A { s["poly_selected"]=notes return true }
      if k==key.KEY_R && rows.len>0 {
         ;; One undo entry. Scale by onset so chords stay together and
         ;; sparse phrases keep their timing and velocity differences.
         mut int first=tl.STEPS,last=0
         for row in rows {
            if int(row[1])<first { first=int(row[1]) }
            if int(row[1])>last { last=int(row[1]) }
         }
         if last==first { s["message"]="Select at least two onsets for a velocity ramp" return true }
         mut list ramp=[]
         for row in rows {
            def event=_event(row)
            def int delta=48*(int(row[1])-first)/(last-first)-24
            event[3]=_clamp(int(event[3])+(shift ? -delta : delta),1,127)
            ramp=ramp.append(event)
         }
         _=_commit(s,ctx,rows,ramp)
         return true
      }
      if k==key.KEY_L && rows.len>0 {
         ;; Legato across the selection. Simultaneous notes form one
         ;; chord. Preserve the final release and every onset/velocity.
         mut list joined=[]
         for row in rows {
            def event=_event(row)
            mut int next=_count(ctx)
            for other in rows {
               def int step_at=int(other[1])
               if step_at>int(row[1]) && step_at<next { next=step_at }
            }
            if next<_count(ctx) { event[2]=next-int(row[1]) }
            joined=joined.append(event)
         }
         _=_commit(s,ctx,rows,joined)
         return true
      }
      if k==key.KEY_C || k==key.KEY_X {
         s["poly_clipboard"]=_copy(rows)
         if k==key.KEY_X && rows.len>0 { _=_commit(s,ctx,rows,[]) }
         return true
      }
      if k==key.KEY_V { return _paste(s,ctx,s.get("poly_clipboard",[]),step) }
      if k==key.KEY_D {
         mut int end=0
         for n in rows { if int(n[1])+int(n[3])>end { end=int(n[1])+int(n[3]) } }
         return _paste(s,ctx,_copy(rows),end)
      }
      return false
   }
   if k==key.KEY_DELETE || k==key.KEY_BACKSPACE {
      if rows.len==0 {
         def n=_find(notes,step,pitch)
         if n.len>0 { _=_commit(s,ctx,[n],[]) }
      } else { _=_commit(s,ctx,rows,[]) }
      return true
   }
   if k==key.KEY_LEFT || k==key.KEY_RIGHT {
      def int delta=k==key.KEY_LEFT ? -1 : 1
      if rows.len>0 && (alt || shift) {
         _=_commit(s,ctx,rows,_transform(ctx,rows,alt ? delta : 0,0,shift && !alt ? delta : 0))
      } else {
         def int dst=_clamp(step+delta,0,_count(ctx)-1)
         def n=_find(notes,dst,pitch)
         _selection(s,ctx,n.len>0 ? [n] : [],dst,pitch)
      }
   } elif k==key.KEY_UP || k==key.KEY_DOWN || k==key.KEY_EQUAL || k==key.KEY_MINUS {
      def int delta=(k==key.KEY_UP || k==key.KEY_EQUAL ? 1 : -1)*(shift ? 12 : 1)
      if rows.len>0 {
         if _commit(s,ctx,rows,_transform(ctx,rows,0,delta,0)) { audition(s,int(s.get("note",60))) }
      } else {
         s["note"]=_clamp(pitch+delta,1,127)
         audition(s,int(s["note"]))
      }
   } elif k==key.KEY_HOME || k==key.KEY_END {
      _selection(s,ctx,[],k==key.KEY_HOME ? 0 : _count(ctx)-1,pitch)
   } elif k==key.KEY_PAGE_UP || k==key.KEY_PAGE_DOWN {
      s["piano_high"]=_clamp(int(s.get("piano_high",71))+(k==key.KEY_PAGE_UP ? 12 : -12),1,127)
      s["piano_reveal"]=false
      return true
   } elif k==key.KEY_ENTER {
      def int length=_clamp(int(s.get("poly_draw_length",1)),1,_count(ctx)-step)
      def int velocity=_clamp(int(s.get("poly_draw_velocity",100)),1,127)
      if _commit(s,ctx,[],[[step,pitch,length,velocity]]) { audition(s,pitch,velocity) }
   } else { return false }
   s["piano_reveal"]=true
   true
}

fn _inside(list r,f64 x,f64 y) bool {
   r.len==4 && x>=float(r[0]) && y>=float(r[1]) && x<float(r[0])+float(r[2]) && y<float(r[1])+float(r[3])
}

fn _velocity_hit(dict s,list ctx,f64 x,f64 y) list {
   if !_same(s.get("poly_context",[]),ctx) { return [] }
   for hit in s.get("poly_velocity_hits",[]) {
      if _inside(hit[0],x,y) { return hit }
   }
   []
}

fn _preview(dict s,list drag,list at,f64 y) list {
   if drag.len!=6 { return [] }
   def list ctx=drag[0]
   def kind=drag[1]
   def int step=int(drag[2]),pitch=int(drag[3])
   def list rows=drag[4]
   if kind=="select" { return [] }
   if kind=="velocity" {
      def r=drag[5]
      def int v=_clamp(int((float(r[1])+float(r[3])-y)*127.0/float(r[3])+0.5),1,127)
      return _transform(ctx,rows,0,0,0,v)
   }
   if int(at[0])<0 { return [] }
   def int dx=int(at[0])-step,dy=int(at[1])-pitch
   if kind=="draw" {
      def int start=dx<0 ? step+dx : step
      def int length=dx==0 ? _clamp(int(s.get("poly_draw_length",1)),1,_count(ctx)-start) : (dx<0 ? 1-dx : dx+1)
      return [[start,pitch,length,_clamp(int(s.get("poly_draw_velocity",100)),1,127)]]
   }
   _transform(ctx,rows,kind=="move" ? dx : 0,kind=="move" ? dy : 0,kind=="resize" ? dx : 0)
}

fn _marquee(list drag,list at) list {
   if drag.len!=6 || int(at[0])<0 { return [] }
   def int a=int(drag[2]),b=int(at[0]),p=int(drag[3]),q=int(at[1])
   [a<b ? a : b,a>b ? a : b,p<q ? p : q,p>q ? p : q]
}

fn _select_box(dict s,list ctx,list drag,list box) {
   if box.len!=4 { return }
   mut list chosen=drag[4]
   def list notes=_notes(s,ctx)
   for n in notes {
      def int start=int(n[1]),pitch=int(n[2]),end=start+int(n[3])-1
      if start<=int(box[1]) && end>=int(box[0]) && pitch>=int(box[2]) && pitch<=int(box[3]) && !_contains(chosen,n) {
         chosen=chosen.append(n)
      }
   }
   if chosen.len>0 {
      def n=chosen[0]
      _selection(s,ctx,chosen,int(n[1]),int(n[2]))
   } else { _selection(s,ctx,[],int(box[0]),int(box[3])) }
}

fn event(dict s,int typ,dict data,list ctx,list at) bool {
   if typ==key.EVENT_KEY_PRESSED { return _key(s,data,ctx) }
   if typ==key.EVENT_KEY_RELEASED { audition_stop(s) return false }
   if typ!=key.EVENT_MOUSE_BUTTON_PRESSED && typ!=key.EVENT_MOUSE_BUTTON_RELEASED && typ!=key.EVENT_MOUSE_POS_CHANGED { return false }
   def f64 x=float(data.get("x",-1)),y=float(data.get("y",-1))
   def list drag=s.get("poly_drag",[])
   if typ==key.EVENT_MOUSE_POS_CHANGED {
      if drag.len!=6 { return false }
      s["poly_preview"]=_same(drag[0],ctx) ? _preview(s,drag,at,y) : []
      s["poly_marquee"]=_same(drag[0],ctx) && drag[1]=="select" ? _marquee(drag,at) : []
      ;; Follow pitch changes of a moved or drawn note with the preview.
      if (drag[1]=="move" || drag[1]=="draw") && int(at[0])>=0 {
         def int pitch=drag[1]=="draw" ? int(drag[3]) : _clamp(int(at[1]),1,127)
         if pitch!=int(s.get("piano_audition",0)) && int(s.get("piano_audition",0))>0 { audition(s,pitch) }
      }
      return true
   }
   def int button=int(data.get("button",-1))
   if typ==key.EVENT_MOUSE_BUTTON_RELEASED {
      if button==0 { audition_stop(s) }
      if button!=0 || drag.len!=6 { return false }
      s["poly_drag"]=[] s["poly_preview"]=[] s["poly_marquee"]=[]
      def list copying=s.get("poly_copy",[])
      s["poly_copy"]=[]
      if _same(drag[0],ctx) {
         if drag[1]=="select" { _select_box(s,ctx,drag,_marquee(drag,at)) }
         else {
            def list candidate=_preview(s,drag,at,y)
            if copying.len==2 && drag[1]=="move" {
               ;; Ctrl/Alt drag: copy in place of a move. A Ctrl click
               ;; without movement toggles the note in the selection.
               if candidate.len>0 && !_unchanged(drag[4],candidate) { _=_commit(s,ctx,[],candidate) }
               elif copying[1] {
                  def list found=copying[0]
                  mut list chosen=[]
                  for n in s.get("poly_selected",[]) { if !_same(n,found) { chosen=chosen.append(n) } }
                  if chosen.len==s.get("poly_selected",[]).len { chosen=chosen.append(found) }
                  s["poly_selected"]=chosen
               }
            } elif candidate.len>0 { _=_commit(s,ctx,drag[4],candidate) }
         }
      }
      return true
   }
   if gui.any_popup_open() || (button!=0 && button!=1) { return false }
   ;; The visible keyboard is a pitch picker, never an implicit note edit.
   def list keys=s.get("piano_keys_rect",[])
   if button==0 && _same(s.get("poly_context",[]),ctx) && _inside(keys,x,y) {
      def list r=s["piano_rect"]
      if r.len!=8 || float(r[7])<=0.0 { return false }
      def int pitch=int(r[6])-int((y-float(r[1]))/float(r[7]))
      if pitch<1 || pitch>127 { return false }
      def int step=_clamp(int(s.get("cursor",1))-1,0,_count(ctx)-1)
      def list notes=prepare(s,ctx)
      ;; A key selects every note in its row (Shift adds) and plays it.
      def bool add=(int(data.get("mods",data.get("mod",0)))&key.MOD_SHIFT)!=0
      mut list row=add ? s.get("poly_selected",[]) : []
      for n in notes { if int(n[2])==pitch && !_contains(row,n) { row=row.append(n) } }
      gui.clear_focus()
      _selection(s,ctx,row,step,pitch)
      s["piano_reveal"]=false
      audition(s,pitch)
      return true
   }
   def list velocity_hit=_velocity_hit(s,ctx,x,y)
   if int(at[0])<0 && velocity_hit.len==0 { return false }
   def list notes=prepare(s,ctx)
   def list found=velocity_hit.len>0 ? velocity_hit[1] : _find(notes,int(at[0]),int(at[1]))
   if found.len>0 && !_contains(notes,found) { return false }
   gui.clear_focus()
   def int tool=int(s.get("poly_tool",0))
   def int mods=int(data.get("mods",data.get("mod",0)))
   def bool shift=(mods&key.MOD_SHIFT)!=0,ctrl=(mods&key.MOD_CONTROL)!=0,alt=(mods&key.MOD_ALT)!=0
   s["poly_copy"]=[]
   if button==1 || (tool==2 && velocity_hit.len==0) {
      if found.len>0 && velocity_hit.len==0 {
         _selection(s,ctx,[found],int(found[1]),int(found[2]))
         _=_commit(s,ctx,[found],[])
      }
      return true
   }
   if found.len==0 {
      def list prior=s.get("poly_selected",[])
      _selection(s,ctx,[],int(at[0]),int(at[1]))
      if tool==1 || shift {
         s["poly_drag"]=[ctx,"select",int(at[0]),int(at[1]),shift ? prior : [],[]]
         s["poly_marquee"]=_marquee(s["poly_drag"],at)
      } else {
         s["poly_drag"]=[ctx,"draw",int(at[0]),int(at[1]),[],[]]
         audition(s,int(at[1]),int(s.get("poly_draw_velocity",100)))
      }
   } else {
      def list prior=s.get("poly_selected",[])
      mut list chosen=[found]
      if shift {
         chosen=[]
         for n in prior { if !_same(n,found) { chosen=chosen.append(n) } }
         if !_contains(prior,found) { chosen=chosen.append(found) }
         _selection(s,ctx,chosen,int(found[1]),int(found[2]))
         s["poly_drag"]=[] s["poly_preview"]=[] s["poly_marquee"]=[]
         return true
      }
      def bool was=_contains(prior,found)
      if was { chosen=prior }
      elif ctrl && velocity_hit.len==0 { chosen=slice(prior,0,prior.len).append(found) }
      if (ctrl || alt) && velocity_hit.len==0 { s["poly_copy"]=[found,ctrl && was] }
      if velocity_hit.len==0 { audition(s,int(found[2]),int(found[4])) }
      def int step=velocity_hit.len>0 ? int(found[1]) : int(at[0])
      _selection(s,ctx,chosen,step,int(found[2]))
      mut str kind="move"
      if velocity_hit.len>0 { kind="velocity" }
      else {
         def r=s["piano_rect"]
         def f64 edge=float(r[0])+float(int(found[1])+int(found[3])-int(r[4]))*float(r[5])
         def f64 handle=float(r[5])*0.22
         if handle>9.0*gui.scale() { handle=9.0*gui.scale() }
         if edge<=float(r[0])+float(r[2])+0.1 && x>=edge-handle { kind="resize" }
      }
      s["poly_drag"]=[ctx,kind,step,int(found[2]),chosen,velocity_hit.len>0 ? velocity_hit[0] : []]
   }
   s["poly_preview"]=_preview(s,s["poly_drag"],at,y)
   true
}

fn tools(dict s,list ctx,f64 scale) {
   def list labels=["Draw","Select","Erase","All","Copy","Cut","Paste","Repeat","Delete","Listen"]
   def list icons=["code_edit","frame_selection","remove","checklist","copy","cut","paste","duplicate","trash","play"]
   def list ids=["poly_toolDraw","poly_toolSelect","poly_toolErase","poly_all","poly_copy","poly_cut","poly_paste","poly_duplicate","poly_delete","poly_listen"]
   def list keys=[0,0,0,key.KEY_A,key.KEY_C,key.KEY_X,key.KEY_V,key.KEY_D,key.KEY_DELETE,0]
   def list tips=["Draw on empty grid; drag notes to move or resize","Drag an empty area to select notes; Shift or Ctrl click adds or removes","Click a note to erase only that pitch","All Ctrl A · Legato Ctrl L · Crescendo Ctrl R · Decrescendo Ctrl Shift R","Copy selected notes (Ctrl C)","Cut selected notes (Ctrl X)","Paste at cursor (Ctrl V)","Repeat selection after its end (Ctrl D)","Delete selected notes (Delete)","Hear notes while drawing, selecting and from the keyboard strip"]
   def f64 w=gui.remaining_w(),h=26.0*scale,gap=3.0*scale
   ;; The three editing modes are the primary tools; clipboard operations
   ;; stay as compact labeled icons. Keep every action accessible at any size.
   def bool wide=w>=540.0*scale,full=w>=842.0*scale
   def int columns=wide ? 10 : _clamp(int((w+gap)/(32.0*scale+gap)),1,10)
   mut int first=0
   while first<labels.len {
      def int n=_clamp(labels.len-first,1,columns)
      def f64 bw=min((full ? 144.0 : 38.0)*scale,(w-gap*float(n-1))/float(n))
      mut list widths=[]
      for i in range(n) { widths=widths.append(!full && wide && first+i<3 ? 82.0*scale : bw) }
      gui.layout_row(widths,gap)
      for i in range(n) {
         def int k=first+i
         def bool tool=k<3
         def bool chosen=(tool && int(s.get("poly_tool",0))==k) || (k==9 && s.get("piano_preview",true))
         def bool have=s.get("poly_selected",[]).len>0
         def bool disabled=!tool && k!=9 && (k==6 ? s.get("poly_clipboard",[]).len==0 : (k==3 ? false : !have))
         gui.begin_disabled(disabled)
         def bool pressed=full || (wide && tool) ?
         actions.button(ids[k],icons[k],labels[k],tips[k],full ? bw : 82.0*scale,h,chosen) :
         actions.icon(ids[k],icons[k],labels[k],tips[k],bw,h,chosen)
         if pressed {
            if k==9 {
               s["piano_preview"]=!s.get("piano_preview",true)
               if !s["piano_preview"] { audition_stop(s) }
            } elif tool {
               s["poly_tool"]=k
               s["poly_drag"]=[] s["poly_preview"]=[] s["poly_marquee"]=[]
            } else { _=_key(s,{"key":keys[k],"mods":k==8 ? 0 : key.MOD_CONTROL},ctx) }
            gui.clear_focus()
         }
         gui.end_disabled()
      }
      first+=n
   }
}

fn note_fields(dict s,list ctx,f64 scale) {
   def list rows=s.get("poly_selected",[])
   def int count=_count(ctx)
   def int length=rows.len>0 ? int(rows[0][3]) : _clamp(int(s.get("poly_draw_length",1)),1,count)
   ;; Don't normalize a crossing note just by drawing a shorter-bar inspector.
   def int length_max=length>count ? length : count
   def int velocity=rows.len>0 ? _clamp(int(rows[0][4]),1,127) : _clamp(int(s.get("poly_draw_velocity",100)),1,127)
   def int pitch=rows.len>0 ? int(rows[0][2]) : _clamp(int(s.get("note",60)),1,127)
   def f64 w=gui.remaining_w(),gap=3.0*scale
   def bool wide=w>=570.0*scale
   def bool transpose=w>=850.0*scale
   def f64 field=min(142.0*scale,(w-gap*3.0-(transpose ? 420.0*scale : (wide ? 168.0*scale : 0.0)))/3.0)
   def str context=rows.len>1 ? to_str(rows.len)+" notes selected" : (rows.len==1 ? tracker.pitch_name(pitch)+" · Step "+to_str(int(rows[0][1])+1) : tracker.pitch_name(pitch)+" · New note")
   ;; Three stable fields on one line even when space is tight. The context
   ;; label is part of the row at full size and remains visible on compact panes.
   if !wide { gui.text_colored(context,design.track_color(int(ctx[0]))) }
   def bool dynamics=w>=1140.0*scale
   if dynamics {
      gui.layout_row([field,field,field,0.0,88.0*scale,110.0*scale,110.0*scale,56.0*scale,49.0*scale,49.0*scale,56.0*scale],gap)
   } elif transpose {
      gui.layout_row([field,field,field,0.0,56.0*scale,49.0*scale,49.0*scale,56.0*scale],gap)
   } else { gui.layout_row(wide ? [field,field,field,0.0] : [field,field,field],gap) }
   def int next_pitch=gui.drag_int("poly_pitch",rows.len>1 ? "Pitch rel." : "Pitch",pitch,0.3,1,127,field)
   def int next_len=gui.drag_int("poly_length",rows.len>1 ? "Steps rel." : "Steps",length,0.2,1,length_max,field)
   def int next_vel=gui.drag_int("poly_velocity","Velocity",velocity,0.5,1,127,field)
   if wide { gui.text_cell(context) }
   if dynamics {
      gui.begin_disabled(rows.len<2)
      for name in ["Legato","Crescendo","Decrescendo"] {
         if gui.button("poly_action"+name,name,0.0,gui._labelled_h("Pitch")) {
            _=_key(s,{"key":name=="Legato" ? key.KEY_L : key.KEY_R,"mods":key.MOD_CONTROL|(name=="Decrescendo" ? key.MOD_SHIFT : 0)},ctx)
            gui.clear_focus()
         }
         _=gui.tooltip(name=="Legato" ? "Join selected notes · Ctrl L" : (name=="Crescendo" ? "Raise velocity across the phrase · Ctrl R" : "Lower velocity across the phrase · Ctrl Shift R"))
      }
      gui.end_disabled()
   }
   if transpose {
      for semis in [-12,-1,1,12] {
         def str text=(semis>0 ? "+" : "")+to_str(semis)
         mut bool fits=pitch+semis>=1 && pitch+semis<=127
         for row in rows { if int(row[2])+semis<1 || int(row[2])+semis>127 { fits=false } }
         gui.begin_disabled(!fits)
         if gui.button("poly_transpose"+text,text,0.0,gui._labelled_h("Pitch")) {
            if rows.len>0 { _=_commit(s,ctx,rows,_transform(ctx,rows,0,semis,0)) }
            else { s["note"]=pitch+semis }
            s["piano_reveal"]=true
         }
         gui.tooltip((rows.len>0 ? "Transpose selection " : "Change drawing pitch ")+text+" semitones")
         gui.end_disabled()
      }
   }
   if rows.len>0 {
      if next_len!=length || next_vel!=velocity || next_pitch!=pitch {
         _=_commit(s,ctx,rows,_transform(ctx,rows,0,next_pitch-pitch,next_len-length,next_vel!=velocity ? next_vel : -1))
      }
   } else {
      s["poly_draw_length"]=next_len s["poly_draw_velocity"]=next_vel
      if next_pitch!=pitch { s["note"]=next_pitch s["piano_reveal"]=true }
   }
}

fn _paint_note(list r,list n,list color,bool selected,bool outline,f64 scale) {
   def int start=int(n[0]),pitch=int(n[1]),length=int(n[2])
   def int first=int(r[4]),rows=int(float(r[3])/float(r[7])+0.5),number=int(float(r[2])/float(r[5])+0.5)
   def int row=int(r[6])-pitch
   def int a=start<first ? first : start,b=start+length>first+number ? first+number : start+length
   if row<0 || row>=rows || a>=b { return }
   def f64 unit=float(r[5]),rh=float(r[7])
   def f64 pad_x=min(1.0*scale,unit*0.10),pad_y=min(1.5*scale,rh*0.10)
   def f64 left=float(r[0])+float(a-first)*unit+pad_x,top=float(r[1])+float(row)*rh+pad_y
   def f64 width=float(b-a)*unit-2.0*pad_x,height=rh-2.0*pad_y
   if width<=1.0 || height<=1.0 { return }
   def f64 radius=min(2.0*scale,min(width,height)*0.20)
   if outline {
      gui.paint_rect(left,top,width,height,[float(color[0]),float(color[1]),float(color[2]),0.20])
      _=graph.stroke([[left,top],[left+width,top],[left+width,top+height],[left,top+height],[left,top]],color,1.5)
      return
   }
   def list ink=[0.08,0.07,0.10,1.0]
   def f64 inset=min(selected ? 1.5*scale : 1.0,min(width,height)*0.15)
   def list fill=selected ? design.blend(color,[1.0,1.0,1.0,1.0],0.12) : color
   _=gui.paint_rounded_rect(left,top,width,height,radius,selected ? gui.theme_color("text") : design.blend(color,ink,0.42))
   _=gui.paint_rounded_rect(left+inset,top+inset,width-2.0*inset,height-2.0*inset,max(0.0,radius-inset),fill)
   if b==start+length && width>=10.0*scale && height>=8.0*scale {
      def f64 edge=min(4.0*scale,max(1.5*scale,unit*0.18))
      gui.paint_rect(left+width-inset-edge,top+inset,edge,height-2.0*inset,design.blend(fill,ink,0.30))
   }
   if width>=32.0*scale && height>=12.0*scale {
      gui.push_clip_rect(left+inset,top+inset,width-2.0*inset,height-2.0*inset)
      gui.paint_text(left+4.0*scale,top+max(0.0,(height-13.0*scale)*0.5),tracker.pitch_name(pitch),ink,true)
      gui.pop_clip_rect()
   }
}

fn draw_notes(dict s,list ctx,f64 scale) {
   def list notes=prepare(s,ctx)
   def list r=s["piano_rect"],selected=s.get("poly_selected",[])
   def color=design.track_color(int(ctx[0]))
   gui.push_clip_rect(float(r[0]),float(r[1]),float(r[2]),float(r[3]))
   for n in notes {
      def bool picked=_contains(selected,n)
      def tint=picked ? color : (int(n[0])<0 ? design.blend(color,gui.theme_color("surface"),0.17) : color)
      _paint_note(r,_event(n),tint,picked,false,scale)
   }
   for n in s.get("poly_preview",[]) { _paint_note(r,n,gui.theme_color("ok"),false,true,scale) }
   def list box=s.get("poly_marquee",[])
   if box.len==4 {
      def f64 x=float(r[0])+float(int(box[0])-int(r[4]))*float(r[5])
      def f64 y=float(r[1])+float(int(r[6])-int(box[3]))*float(r[7])
      def f64 w=float(int(box[1])-int(box[0])+1)*float(r[5]),h=float(int(box[3])-int(box[2])+1)*float(r[7])
      def color=gui.theme_color("accent")
      gui.paint_rect(x,y,w,h,gui.theme_color_alpha("accent",0.10))
      _=graph.stroke([[x,y],[x+w,y],[x+w,y+h],[x,y+h],[x,y]],color,1.4)
   }
   gui.pop_clip_rect()
}

fn draw_velocity(dict s,list ctx,f64 gutter,f64 scale,f64 height=76.0) {
   def list r=s["piano_rect"],notes=_notes(s,ctx),selected=s.get("poly_selected",[])
   def int first=int(r[4]),number=int(float(r[2])/float(r[5])+0.5)
   def int beat=tracker.beat_steps(s),bar=s.get("session_mode",false) ? 16 : _count(ctx)
   def f64 unit=float(r[5])
   gui.spacer_px(height)
   def box=gui.last_item_rect()
   def f64 x=float(box[0]),y=float(box[1])
   def color=design.track_color(int(ctx[0]))
   mut list hits=[]
   def list surface=gui.theme_color("surface"),border=gui.theme_color("border"),window=gui.theme_color("window"),dim=gui.theme_color("text_dim")
   gui.paint_rect(x,y,gutter+float(r[2]),height,window)
   gui.paint_rect(x,y,gutter,height,surface)
   if gutter>=32.0*scale {
      gui.push_clip_rect(x,y,gutter,height)
      ;; The lane name and the axis share this narrow gutter: measure before
      ;; spelling the name out, and drop the axis marks that would touch it.
      gui.paint_text(x+4.0*scale,y+3.0*scale,gui.menu_label_width("Velocity")<=gutter-8.0*scale ? "Velocity" : "Vel",gui.theme_color("text"),true)
      if height>=56.0*scale { gui.paint_text(x+4.0*scale,y+19.0*scale,"127",dim,true) }
      if height>=76.0*scale { gui.paint_text(x+4.0*scale,y+height*0.5-6.0*scale,"64",dim,true) }
      if height>=56.0*scale { gui.paint_text(x+4.0*scale,y+height-14.0*scale,"1",dim,true) }
      gui.pop_clip_rect()
   }
   gui.paint_rect(x+gutter,y,1.0,height,border)
   for col in range(number) {
      def int step=first+col
      def f64 left=x+gutter+float(col)*unit
      if (step/beat)%2==0 { gui.paint_rect(left,y,unit,height,surface) }
      if step==int(s.get("cursor",1))-1 { gui.paint_rect(left,y,unit,height,design.tint(int(ctx[0]),0.10)) }
      gui.paint_rect(left,y,step%bar==0 ? max(1.0,1.5*scale) : 1.0,height,step%beat==0 ? border : design.blend(surface,border,0.5))
      gui.paint_rect(left,y+height*0.5,unit,1.0,design.blend(surface,border,0.5))
      mut list group=[]
      for n in notes { if int(n[1])==step { group=group.append(n) } }
      if group.len==0 { continue }
      def f64 sub=unit/float(group.len)
      for i in range(group.len) {
         def n=group[i]
         def bool picked=_contains(selected,n)
         mut int velocity=int(n[4])
         def drag=s.get("poly_drag",[])
         def preview=s.get("poly_preview",[])
         if drag.len==6 && drag[1]=="velocity" {
            for j in range(drag[4].len) {
               if j<preview.len && _same(drag[4][j],n) { velocity=int(preview[j][3]) }
            }
         }
         def f64 bx=left+float(i)*sub
         def f64 h=1.0+(height-5.0)*float(velocity)/127.0
         def f64 inset=min(1.5*scale,sub*0.18)
         def f64 bw=sub-2.0*inset
         if bw>0.0 {
            def f64 radius=min(2.0*scale,bw*0.25)
            def f64 top=y+height-h-2.0
            def list ink=picked ? gui.theme_color("text") : color
            _=gui.paint_rounded_rect(bx+inset,top,bw,h,radius,design.blend(surface,color,picked ? 0.46 : 0.23))
            gui.paint_rect(bx+inset,top,bw,min(2.5*scale,h),ink)
            if bw>=29.0*scale && h>=20.0*scale {
               gui.paint_centered_text([bx+inset,top+3.0*scale,bw,16.0*scale],to_str(velocity),ink,true)
            }
         }
         hits=hits.append([[bx,y,sub,height],n])
      }
   }
   gui.paint_rect(x,y,gutter+float(r[2]),1.0,border)
   s["poly_velocity_hits"]=hits
}
