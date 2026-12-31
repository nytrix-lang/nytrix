;; Offline clip arpeggiator. The source is the actual selected bank, not a
;; generated scale. Preview owns independent rows; apply validates and commits
;; exactly one complete clip through the session's normal undo path.
module core.os.render.viewer.apps.daw.arpeggiator(orders,preview,apply,draw)
use core
use core.math (min,max)
use core.os.sound.daw.timeline as tl
use core.os.render.viewer.apps.daw.session as session
use core.os.render.viewer.apps.daw.design as design
use core.os.render.viewer.interface.toolkit.gui as gui

def list orders=["Up","Down","Up/down","As played","Random"]
def list _sources=["Chord changes","Pitch pool"]
def list _rate_labels=["1/16","1/8","1/4"]
def list _rates=[1,2,4]

fn _clamp(int x,int lo,int hi) int { x<lo ? lo : (x>hi ? hi : x) }

fn _valid_settings(int steps,int mode,int order,int octaves,int rate,int gate,int seed) bool {
   steps>=1 && steps<=tl.STEPS && mode>=0 && mode<2 && order>=0 && order<orders.len &&
   octaves>=1 && octaves<=4 && (rate==1 || rate==2 || rate==4) &&
   gate>=1 && gate<=rate && seed>=0 && seed<=999999
}

;; The audible legacy pitch is transposed by its own command. Its velocity
;; uses the same nearest-MIDI-value rounding as the engine's note output.
;; Zero percent remains silent and is not promoted into an audible note.
;; Fractional legacy gates are rounded to the existing whole-step model.
fn _legacy(int pitch,int cmd,int patch,int at) list {
   if pitch<=0 || cmd==256 { return [] }
   def int audible=_clamp(pitch+(cmd>=768 ? cmd-816 : 0),1,127)
   def int velocity=cmd>=257 && cmd<=356 ? (127*(cmd-256)+50)/100 : 127
   def int length=cmd>=513 && cmd<=712 ? _clamp((cmd-512+50)/100,1,2) : (patch==5 ? 6 : (patch==7 ? 3 : 1))
   [audible,velocity,_clamp(length,1,tl.STEPS-at)]
}

fn _onsets(list block,int patch,int steps) list {
   mut list groups=[]
   def list grid=block[0],commands=block[1],events=block[2]
   for at in range(steps) {
      mut list group=[]
      def list legacy=_legacy(int(grid[at]),int(commands[at]),patch,at)
      if legacy.len>0 { group=group.append(legacy) }
      ;; Stable "As played" order: chronological onsets, legacy first at a
      ;; simultaneous onset, then the explicit notes' stored insertion order.
      for row in events {
         if int(row[0])==at { group=group.append([int(row[1]),int(row[3]),int(row[2])]) }
      }
      groups=groups.append(group)
   }
   groups
}

fn _distinct(list group) int {
   mut list seen=[]
   for n in group {
      def int pitch=int(n[0])
      mut bool found=false
      for prior in seen {
         if int(prior)==pitch { found=true break }
      }
      if !found { seen=seen.append(pitch) }
   }
   seen.len
}

;; Pool entries retain their source pitch and velocity, including distinct
;; velocity variants of the same pitch. Only exact pitch/velocity duplicates
;; collapse. Octave expansion never clamps a pitch into a different note.
fn _pool(list group,int octaves,int order) list {
   mut list expanded=[],buckets=[]
   for pitch in range(128) { buckets=buckets.append([]) }
   for oct in range(octaves) {
      for n in group {
         def int pitch=int(n[0])+12*oct
         def int vel=int(n[1])
         if pitch>127 { continue }
         def list bucket=buckets[pitch]
         mut bool duplicate=false
         for prior in bucket {
            if int(prior[1])==vel { duplicate=true break }
         }
         if !duplicate {
            def list note=[pitch,vel]
            buckets[pitch]=bucket.append(note)
            expanded=expanded.append(note)
         }
      }
   }
   if order>=3 { return expanded }
   ;; MIDI's bounded pitch space gives a stable, inexpensive ordering.
   mut list sorted=[]
   for i in range(127) {
      def int pitch=order==1 ? 127-i : i+1
      def list bucket=buckets[pitch]
      for n in bucket { sorted=sorted.append(n) }
   }
   sorted
}

fn _shuffle(int count,int seed,int start,int cycle) list {
   mut list indices=[]
   for i in range(count) { indices=indices.append(i) }
   mut int state=((seed+1)*48271+start*104729+cycle*32749)%2147483646+1
   mut int i=count-1
   while i>0 {
      state=(state*48271)%2147483647
      def int j=state%(i+1)
      def int old=int(indices[i])
      indices[i]=indices[j] indices[j]=old
      i-=1
   }
   indices
}

fn _phrase(list group,int start,int end,int order,int octaves,int rate,int gate,int seed,bool accent) list {
   def list pool=_pool(group,octaves,order)
   if pool.len==0 || end<=start { return [] }
   mut list result=[],shuffled=[]
   mut int pulse=0
   mut int at=start
   while at<end {
      mut int i=pulse%pool.len
      if order==2 && pool.len>1 {
         def int period=2*(pool.len-1)
         def int p=pulse%period
         i=p<pool.len ? p : period-p
      } elif order==4 {
         if i==0 { shuffled=_shuffle(pool.len,seed,start,pulse/pool.len) }
         i=int(shuffled[i])
      }
      def list n=pool[i]
      def int vel=_clamp(int(n[1])+(accent && pulse%4==0 ? 12 : 0),1,127)
      result=result.append([at,int(n[0]),min(gate,end-at),vel])
      pulse+=1 at+=rate
   }
   result
}

;; Very short or wide voicings can otherwise lose a chord tone when an
;; octave-expanded sequence ends partway through its first cycle.
fn _covers(list group,list phrase) bool {
   for n in group {
      def int pitch=int(n[0])
      mut bool found=false
      for row in phrase {
         def int delta=int(row[1])-pitch
         if delta>=0 && delta%12==0 { found=true break }
      }
      if !found { return false }
   }
   true
}

@noinline
@effects(all)
fn _model(list block,int patch,int clip,int steps,int mode,int order,int octaves,int rate,int gate,int seed,bool accent) dict {
   if !_valid_settings(steps,mode,order,octaves,rate,gate,seed) || block.len!=3 ||
   block[0].len!=tl.STEPS || block[1].len!=tl.STEPS || !tl.valid_notes(block[2],block[0]) { return {} }
   def list settings=[steps,mode,order,octaves,rate,gate,seed,accent]
   def list groups=_onsets(block,patch,steps)
   def dict p={"source":block,"clip":clip,"patch":patch,"settings":settings,"events":[],"replacement":[],
      "source_count":0,"removed":0,"groups":0,"skipped":0,"changed":false,"reason":""}
   mut list all_notes=[],changed_steps=[],generated=[]
   mut int source_count=0,first=-1,transformed=0,skipped=0,removed=0
   for at in range(steps) {
      changed_steps=changed_steps.append(false)
      def list group=groups[at]
      if group.len>0 {
         if first<0 { first=at }
         source_count+=group.len
         if mode==1 { all_notes=all_notes.extend(group) }
      }
   }
   p["source_count"]=source_count
   if source_count==0 { p["reason"]="Add notes to this clip to build an arpeggio." return p }
   if mode==1 {
      ;; Pitch pool repeats from the first source onset through the visible
      ;; range. It deliberately rewrites rhythm, only after confirmation.
      generated=_phrase(all_notes,first,steps,order,octaves,rate,gate,seed,accent)
      for at in range(steps) {
         if groups[at].len>0 { changed_steps[at]=true }
      }
      removed=source_count transformed=1
   } else {
      for at in range(steps) {
         def list group=groups[at]
         def int distinct=_distinct(group)
         if distinct<2 { continue }
         mut int end=at+1
         for n in group { end=max(end,at+int(n[2])) }
         end=min(steps,end)
         ;; A chord does not steal the next onset or fill subsequent rests.
         mut int next=at+1
         while next<end {
            if groups[next].len>0 { end=next break }
            next+=1
         }
         def int slots=(end-at+rate-1)/rate
         if slots<distinct { skipped+=1 continue }
         def list phrase=_phrase(group,at,end,order,octaves,rate,gate,seed,accent)
         if !_covers(group,phrase) { skipped+=1 continue }
         generated=generated.extend(phrase)
         changed_steps[at]=true
         removed+=group.len transformed+=1
      }
   }
   p["groups"]=transformed p["skipped"]=skipped p["removed"]=removed
   if generated.len==0 {
      p["reason"]=skipped>0 ? "Chord spans are too short for this rate. Try a faster rate or Pitch pool." :
      "No simultaneous chord onsets. Use Pitch pool for a melody or legacy grid."
      return p
   }
   def list grid=slice(block[0],0,tl.STEPS),commands=slice(block[1],0,tl.STEPS)
   mut bool promoted=false
   for at in range(steps) {
      ;; Muted legacy notes and their commands stay intact.
      if changed_steps[at] && grid[at]>0 && int(commands[at])!=256 { grid[at]=0 promoted=true }
   }
   mut list replacement=[],replaced=[]
   mut bool inserted=false
   def list originals=block[2]
   for row in originals {
      def int at=int(row[0])
      if at>=steps || !changed_steps[at] { replacement=replacement.append([int(row[0]),int(row[1]),int(row[2]),int(row[3])]) }
      else {
         replaced=replaced.append(row)
         if !inserted {
            for n in generated { replacement=replacement.append([int(n[0]),int(n[1]),int(n[2]),int(n[3])]) }
            inserted=true
         }
      }
   }
   if !inserted {
      for row in generated { replacement=replacement.append([int(row[0]),int(row[1]),int(row[2]),int(row[3])]) }
   }
   ;; A repeat of the same monophonic pool must not create an undo entry
   ;; merely because generated rows were regrouped in the backing list.
   if !promoted && eq(replaced,generated) { replacement=block[2] }
   if !tl.valid_notes(replacement,grid) { p["reason"]="Result exceeds the clip's note budget." return p }
   def list next=[grid,commands,replacement]
   p["events"]=generated p["replacement"]=next
   p["changed"]=!eq(block,next)
   if !p["changed"] { p["reason"]="Preview already matches this clip." }
   p
}

@noinline
@effects(all)
fn preview(dict track,int clip,int steps,int mode=0,int order=0,int octaves=1,int rate=1,int gate=1,int seed=1,bool accent=false) dict {
   "Preview actual source note onsets, with explicit replacement and skipped-group counts. Never edits the clip."
   if clip<0 || clip>=tl.PATTERNS { return {} }
   _model(tl.clip_block(track,clip),int(track.get("patch",0)),clip,steps,mode,order,octaves,rate,gate,seed,accent)
}

@noinline
@effects(all)
fn apply(dict s,int lane,int clip,dict p,bool confirmed=false) bool {
   "Commit a confirmed, still-current preview as one undoable edit."
   if !confirmed || lane<0 || lane>=tl.TRACKS || clip<0 || clip>=tl.PATTERNS ||
   p.get("clip",-1)!=clip || !p.get("changed",false) || !is_list(p.get("source")) || !is_list(p.get("replacement")) { return false }
   def dict doc=s.get("doc",{})
   if !tl.valid(doc) { return false }
   def dict track=doc["tracks"][lane]
   def list settings=p.get("settings",[])
   if settings.len!=8 || int(track.get("patch",0))!=p.get("patch",-1) { return false }
   for i in range(7) { if !is_int(settings[i]) { return false } }
   def list old=tl.clip_block(track,clip)
   if !eq(old,p["source"]) { return false }
   ;; Rebuild from current validated source, not a caller-modified result.
   def dict checked=_model(old,int(track.get("patch",0)),clip,int(settings[0]),int(settings[1]),int(settings[2]),
      int(settings[3]),int(settings[4]),int(settings[5]),int(settings[6]),bool(settings[7]))
   if !checked.get("changed",false) || !eq(checked["replacement"],p["replacement"]) { return false }
   if s.get("dirty",false) {
      session.flush(s)
      if s.get("dirty",false) { return false }
   }
   if !session.set_clip_block(s,lane,clip,checked["replacement"]) { return false }
   session.flush(s)
   !s.get("dirty",false)
}

fn _picture(list rows,int steps,int lane,f64 z) {
   def list r=gui.status_rect("preview","group","Arpeggio preview",to_str(rows.len)+" notes",gui.remaining_w(),100.0*z)
   if r.len<4 { return }
   def f64 x=float(r[0]),y=float(r[1]),w=float(r[2]),h=float(r[3])
   gui.paint_rounded_rect(x,y,w,h,4.0*z,gui.theme_color("border"))
   gui.paint_rounded_rect(x+1.0,y+1.0,max(1.0,w-2.0),max(1.0,h-2.0),3.0*z,gui.theme_color("window"))
   if rows.len==0 || w<24.0*z { return }
   mut int low=127,high=1
   for row in rows { low=min(low,int(row[1])) high=max(high,int(row[1])) }
   def f64 pad=6.0*z
   def f64 left=x+pad,top=y+pad,ww=w-pad*2.0,hh=h-pad*2.0
   def f64 nh=min(8.0*z,max(2.0*z,hh/float(high-low+1)))
   for at in range(steps+1) {
      gui.paint_rect(left+ww*float(at)/float(steps),top,1.0,hh,gui.theme_color_alpha("border",at%4==0 ? 0.85 : 0.35))
   }
   def list accent=design.track_color(lane),surface=gui.theme_color("surface")
   for row in rows {
      def f64 xx=left+ww*float(row[0])/float(steps)
      def f64 ratio=high==low ? 0.5 : float(high-int(row[1]))/float(high-low)
      def f64 yy=top+ratio*(hh-nh)
      gui.paint_rect(xx,yy,max(1.0,ww*float(row[2])/float(steps)-1.0),nh,design.blend(surface,accent,0.42+0.58*float(row[3])/127.0))
   }
}

@noinline
@effects(all)
fn draw(dict s,f64 scale) {
   "Compact arpeggiator panel inside the active Generate workspace."
   gui.push_id("arp")
   def f64 z=max(0.5,scale)
   if !is_dict(s.get("arp_state")) { s["arp_state"]={} }
   def dict st=s["arp_state"]
   def int lane=_clamp(int(s.get("track",0)),0,tl.TRACKS-1)
   def int clip=session.selected_clip(s,lane)
   def int count=_clamp(session.step_count(s),1,tl.STEPS)
   def dict track=s["doc"]["tracks"][lane]
   def list banks=["A","B","C","D"]
   def str target=to_str(track.get("name","Track"))+" / Pattern "+to_str(banks[clip])
   def bool wide=gui.remaining_w()>=330.0*z
   gui.text_colored(target+"  |  "+to_str(count)+" steps","text")
   if wide { gui.layout_row([0.0,0.0],5.0*z) }
   def int mode=gui.combo_box("source","Source",_sources,_clamp(int(st.get("mode",0)),0,1))
   def int order=gui.combo_box("order","Direction",orders,_clamp(int(st.get("order",0)),0,orders.len-1))
   if wide { gui.layout_row([0.0,0.0],5.0*z) }
   def int octaves=gui.combo_box("octaves","Octaves",["1","2","3","4"],_clamp(int(st.get("octaves",1)),1,4)-1)+1
   def int rate=int(_rates[gui.combo_box("rate","Rate",_rate_labels,_clamp(int(st.get("rate_index",0)),0,2))])
   def int rate_index=rate==4 ? 2 : (rate==2 ? 1 : 0)
   mut list gates=[]
   for i in range(rate) { gates=gates.append(to_str(i+1)+(i==0 ? " step" : " steps")) }
   if wide { gui.layout_row([0.0,0.0],5.0*z) }
   def int gate=gui.combo_box("gate","Gate length",gates,_clamp(int(st.get("gate",1)),1,rate)-1)+1
   def bool accent=gui.checkbox("accent","Accent pulse 1, 5, 9…",bool(st.get("accent",false)))
   gui.tooltip("Raise these pulses by 12 MIDI velocity, capped at 127")
   mut int seed=_clamp(int(st.get("seed",1)),0,999999)
   if order==4 {
      if wide { gui.layout_row([0.0,0.0],5.0*z) }
      seed=gui.drag_int("seed","Seed",seed,1.0,0,999999)
      if gui.button("next","Next variation") { seed=(seed+1)%1000000 }
   }
   st["mode"]=mode st["order"]=order st["octaves"]=octaves st["rate_index"]=rate_index
   st["gate"]=gate st["accent"]=accent st["seed"]=seed
   gui.text_colored("Gate lengths use whole grid steps.","text_dim")
   if mode==0 {
      gui.text_colored("Spreads simultaneous notes; other onsets stay.","text_dim")
      gui.text_colored("Stops at the chord end or next onset.","text_dim")
   } else {
      gui.text_colored("Repeats source pitches from the first onset.","text_dim")
      gui.text_colored("Replaces the rhythm in the visible range.","warn")
   }
   def list block=tl.clip_block(track,clip)
   def str signature=to_str([lane,clip,count,int(track.get("patch",0)),mode,order,octaves,rate,gate,seed,accent])
   def dict old=st.get("preview",{})
   if st.get("signature","")!=signature || !eq(block,old.get("source",[])) {
      st["preview"]=_model(block,int(track.get("patch",0)),clip,count,mode,order,octaves,rate,gate,seed,accent)
      st["signature"]=signature st["confirm"]=false
   }
   def dict p=st.get("preview",{})
   def list rows=p.get("events",[])
   def bool changed=bool(p.get("changed",false))
   gui.spacing(1.0)
   gui.text_colored(to_str(p.get("source_count",0))+" source notes  |  "+to_str(rows.len)+" arpeggio notes","text")
   if rows.len>0 { _picture(rows,count,lane,z) }
   if int(p.get("skipped",0))>0 {
      gui.text_colored(to_str(p["skipped"])+" short chord(s) kept intact.","warn")
   }
   if p.get("reason","")!="" { gui.text_colored(p["reason"],"text_dim") }
   if changed {
      mut int references=0
      def list bars=s["doc"]["bars"]
      for bar in bars { if int(bar[0])==clip { references+=1 } }
      if references>0 { gui.text_colored("Bank shared by "+to_str(references)+" arrangement bar(s).","warn") }
      gui.text_colored(to_str(p["removed"])+" source onsets replaced; undo available.","warn")
      gui.text_colored("Step commands and later onsets stay.","text_dim")
      st["confirm"]=gui.checkbox("confirm","Replace these source notes",bool(st.get("confirm",false)))
   }
   gui.begin_disabled(!changed || !st.get("confirm",false))
   if gui.button("apply","Apply arpeggio",0.0,30.0*z) {
      if apply(s,lane,clip,p,bool(st.get("confirm",false))) {
         s["message"]="Applied "+to_str(rows.len)+" arpeggio notes in "+target
         st["confirm"]=false st["signature"]=""
      } else { s["message"]="Arpeggio source changed or could not be applied. Preview again." st["signature"]="" }
   }
   gui.end_disabled()
   gui.text_colored("Apply never starts audio. Play with transport.","text_dim")
   gui.pop_id()
}
