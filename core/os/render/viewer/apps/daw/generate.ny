;; Local, deterministic composition into real DAW note events. Preview state
;; belongs to the workspace, never to the saved song or its undo history.
module core.os.render.viewer.apps.daw.generate(keys,scales,styles,roles,scale_intervals,progression,notes,scene_notes,apply,apply_scene,draw)
use core
use core.math (min,max)
use core.os.sound.daw.timeline as tl
use core.os.render.viewer.apps.daw.session as session
use core.os.render.viewer.apps.daw.actions as actions
use core.os.render.viewer.apps.daw.design as design
use core.os.render.viewer.apps.daw.arpeggiator as arp
use core.os.render.viewer.interface.toolkit.gui as gui

def list keys=["C","C#","D","D#","E","F","F#","G","G#","A","A#","B"]
def list scales=["Major","Natural minor","Dorian","Mixolydian","Harmonic minor"]
def list styles=["House","Breakbeat","Ambient","Minimal"]
def list roles=["Drums","Bass","Chords","Arpeggio","Melody"]
def list _density_names=["Sparse","Balanced","Busy","Full"]
def list _scale_rows=[[0,2,4,5,7,9,11],[0,2,3,5,7,8,10],[0,2,3,5,7,9,10],[0,2,4,5,7,9,10],[0,2,3,5,7,8,11]]
def list _progressions=[[0,4,5,3],[0,5,3,4],[0,3,4,4],[0,2,3,4],[0,3,1,4],[0,5,1,4],[0,0,3,4],[0,5,3,0]]

fn _clamp(int value,int lo,int hi) int {
   if value<lo { return lo }
   if value>hi { return hi }
   value
}

fn _mod(int value,int divisor) int {
   def int r=value%divisor
   if r<0 { return r+divisor }
   r
}

;; An integer-only indexed random stream. Rhythm, pitch and accent decisions
;; have separate salts, so asking for another role or density never advances
;; the harmonic stream or depends on a frame, clock, system RNG or host.
fn _roll(int seed,int salt,int index,int count) int {
   mut int n=(_mod(seed,2147483646)+salt*104729+index*32749)%2147483646+1
   n=(n*48271)%2147483647
   n=((n^(n>>13))*69621)%2147483647
   n%count
}

fn scale_intervals(int scale) list {
   "A fresh list of semitone offsets for the selected diatonic scale."
   def list row=_scale_rows[_clamp(scale,0,scales.len-1)]
   slice(row,0,row.len)
}

fn progression(int seed,int style=0) list {
   "Four shared zero-based scale degrees, starting at tonic."
   def int pick=_roll(seed,17+_clamp(style,0,styles.len-1)*11,0,_progressions.len)
   def list row=_progressions[pick]
   slice(row,0,row.len)
}

fn _pitch(int root,list intervals,int base,int degree) int {
   def int index=_mod(degree,intervals.len)
   def int oct=(degree-index)/intervals.len
   _clamp(base+root+int(intervals[index])+oct*12,1,127)
}

fn _section(int steps) int {
   ;; Four harmonic slots in the normal 16/32-step bars. Shorter or odd
   ;; meters use at least a beat per slot and truncate the final phrase.
   _clamp((steps+3)/4,4,8)
}

fn _degree(list harmony,int step,int section) int {
   int(harmony[_clamp(step/section,0,harmony.len-1)])
}

fn _event(int seed,int salt,int step,int pitch,int length,int velocity,int steps) list {
   def int gate=_clamp(length,1,steps-step)
   def int vel=_clamp(velocity+_roll(seed,salt,step*128+pitch,13)-6,1,127)
   [step,pitch,gate,vel]
}

fn _drums(int seed,int style,int density,int steps) list {
   mut list out=[]
   for at in range(steps) {
      def int beat=at%16
      def int pulse=at%4
      mut bool kick=at==0
      mut bool snare=false
      mut bool hat=false
      if style==0 {
         kick=kick || pulse==0
         snare=beat==4 || beat==12
         hat=pulse==2 || (density>=3 && pulse==0)
         if density>=4 && beat==15 { kick=true }
      } elif style==1 {
         kick=kick || beat==0 || beat==10 || (density>=2 && beat==6)
         snare=beat==4 || beat==12
         hat=at%2==0 && (density>=2 || pulse==2)
         if density>=3 && (beat==7 || beat==15) { snare=true }
      } elif style==2 {
         kick=kick || beat==0 || (density>=3 && beat==10)
         snare=beat==8
         hat=beat==6 || beat==14 || (density>=3 && pulse==2)
      } else {
         kick=kick || at%8==0 || (density>=3 && beat==14)
         snare=beat==4 || beat==12
         hat=pulse==2 && (density>=2 || beat==6 || beat==14)
      }
      if density>=3 && pulse==3 && _roll(seed,51+style,at,4)<density-2 { hat=true }
      if density>=4 && pulse==1 && _roll(seed,58+style,at,4)==0 { kick=true }
      if kick { out=out.append(_event(seed,61,at,36,1,pulse==0 ? 108 : 91,steps)) }
      if snare { out=out.append(_event(seed,62,at,38,1,pulse==0 ? 99 : 66,steps)) }
      if hat {
         def bool open=pulse==2 && density>=2 && _roll(seed,63+style,at,5)==0
         def int pitch=open ? 46 : 42
         out=out.append(_event(seed,64,at,pitch,open ? 2 : 1,pulse==2 ? 78 : 57,steps))
      }
   }
   out
}

fn _chord_onsets(int style,int density,int steps,int section) list {
   mut list out=[]
   for at in range(steps) {
      def int local=at%section
      mut bool hit=local==0
      if style==0 && density>=2 { hit=hit || local==section/2 }
      if style==1 && density>=2 && section>=4 { hit=hit || local==section-2 }
      if style==2 && density>=4 && section>=6 { hit=hit || local==section/2 }
      if style==3 && density>=3 && section>=4 { hit=hit || local==section-1 }
      if density>=4 && style!=2 && section>=6 { hit=hit || local==2 }
      if hit { out=out.append(at) }
   }
   out
}

fn _chords(int seed,int root,list intervals,list harmony,int style,int density,int steps,int section) list {
   def list onsets=_chord_onsets(style,density,steps,section)
   mut list out=[]
   for i in range(onsets.len) {
      def int at=int(onsets[i])
      def int degree=_degree(harmony,at,section)
      def int next=int(onsets.get(i+1,steps))
      def int remaining=_clamp(next-at,1,steps-at)
      mut int length=remaining
      if style==0 || style==1 { length=_clamp(remaining-1,1,remaining) }
      if style==3 { length=_clamp(remaining,1,3) }
      def int voices=density>=4 || (style==2 && density>=3) ? 4 : 3
      def int inversion=_roll(seed,73,at/section,3)
      for voice in range(voices) {
         def int tone=(voice+inversion)%voices
         def int octave=voice+inversion>=voices ? intervals.len : 0
         def int pitch=_pitch(root,intervals,48,degree+2*tone+octave)
         out=out.append(_event(seed,75,at,pitch,length,88-voice*4,steps))
      }
   }
   out
}

fn _mono_onsets(int seed,int style,int role,int density,int steps,int section) list {
   mut list out=[]
   for at in range(steps) {
      def int local=at%section
      def int beat=at%8
      mut bool hit=local==0
      if role==1 {
         if style==0 { hit=hit || beat==4 || (density>=2 && at%4==2) }
         elif style==1 { hit=hit || beat==6 || (density>=2 && beat==3) }
         elif style==2 { hit=hit || (density>=3 && local==section/2) }
         else { hit=hit || (density>=2 && beat==4) }
         if density>=3 && local==section-1 { hit=true }
         if density>=4 && _roll(seed,81+style,at,5)==0 { hit=true }
      } elif role==3 {
         if style==0 { hit=hit || at%4==0 || (density>=2 && at%2==0) }
         elif style==1 { hit=hit || beat==3 || beat==6 || (density>=2 && beat==2) }
         elif style==2 { hit=hit || (density>=2 && local==section/2) }
         else { hit=hit || at%4==2 || (density>=3 && at%4==0) }
         if density>=3 && style!=2 && beat==7 { hit=true }
         if density>=4 && (style!=2 || at%2==0) { hit=true }
      } else {
         if style==0 { hit=hit || (density>=2 && (beat==3 || beat==6)) }
         elif style==1 { hit=hit || beat==3 || (density>=2 && beat==7) }
         elif style==2 { hit=hit || (density>=3 && local==section/2) }
         else { hit=hit || (density>=2 && beat==6) }
         if density>=3 && local==section-1 { hit=true }
         if density>=4 && _roll(seed,89+style,at,4)==0 { hit=true }
      }
      if hit { out=out.append(at) }
   }
   out
}

fn _mono(int seed,int root,list intervals,list harmony,int style,int role,int density,int steps,int section) list {
   def list onsets=_mono_onsets(seed,style,role,density,steps,section)
   def list arp=[0,2,4,2,0,4,2,4]
   def list motif=[0,2,4,1,2,-1,0,3]
   def int turn=_roll(seed,91,style,arp.len)
   mut list out=[]
   for i in range(onsets.len) {
      def int at=int(onsets[i]),local=at%section
      def int next=int(onsets.get(i+1,steps))
      def int remaining=_clamp(next-at,1,steps-at)
      def int chord=_degree(harmony,at,section)
      mut int degree=chord
      mut int base=60
      mut int length=remaining
      mut int velocity=87
      if role==1 {
         base=36
         velocity=local==0 ? 105 : 91
         if local!=0 {
            def int pick=_roll(seed,93+style,at,5)
            if pick==1 || pick==2 { degree=chord+4 }
            elif pick==3 { degree=chord+2 }
            elif pick==4 && density>=3 { degree=chord-1 }
         }
         if style!=2 { length=_clamp(remaining-1,1,remaining) }
      } elif role==3 {
         base=60
         velocity=local==0 ? 89 : 75
         degree=chord+int(arp[(i+turn)%arp.len])
         if local==0 { degree=chord }
         if density>=3 && _roll(seed,95,at,6)==0 { degree+=intervals.len }
         if style!=2 { length=1 }
      } else {
         base=60
         velocity=local==0 ? 98 : 82
         if local!=0 {
            degree=chord+int(motif[(i+turn)%motif.len])
            if density>=3 && _roll(seed,97+style,at,5)==0 { degree+=1 }
         } elif at>0 {
            degree=chord+2*_roll(seed,99,at/section,3)
         }
         ;; A final tonic (where the rhythm has room) closes the phrase.
         if i==onsets.len-1 && onsets.len>1 { degree=0 }
         if style!=2 && remaining>2 { length=remaining-1 }
      }
      out=out.append(_event(seed,101+role,at,_pitch(root,intervals,base,degree),length,velocity,steps))
   }
   out
}

@noinline
fn notes(int seed,int key=0,int scale=0,int style=0,int role=1,int density=2,int steps=32,int variant=0) list {
   "Generate independent [step,pitch,length,velocity] rows. Same inputs produce exactly the same notes."
   def int count=_clamp(steps,1,tl.STEPS)
   def int d=_clamp(density,1,4)
   def int st=_clamp(style,0,styles.len-1)
   def int voice=_clamp(role,0,roles.len-1)
   ;; A scene varies rhythm and voicing by lane without changing the
   ;; shared harmonic progression. The default variant is the solo clip.
   def int voice_seed=_mod(seed,2147483646)+_mod(variant,1024)*7919
   if voice==0 { return _drums(voice_seed,st,d,count) }
   def list intervals=scale_intervals(scale)
   def list harmony=progression(seed,st)
   def int section=_section(count)
   def int root=_mod(key,12)
   if voice==2 { return _chords(voice_seed,root,intervals,harmony,st,d,count,section) }
   _mono(voice_seed,root,intervals,harmony,st,voice,d,count,section)
}

fn _same_rows(list a,list b) bool {
   if a.len!=b.len { return false }
   for i in range(a.len) {
      def list lhs=a[i],rhs=b[i]
      if lhs.len!=4 || rhs.len!=4 { return false }
      for j in range(4) { if int(lhs[j])!=int(rhs[j]) { return false } }
   }
   true
}

fn _inside(list block,int steps) list {
   mut list result=[]
   def list stored=block[2]
   for row in stored {
      if int(row[0])<steps { result=result.append(row) }
   }
   result
}

fn _matches(list block,list generated,int steps) bool {
   if block.len!=3 { return false }
   for at in range(steps) { if int(block[0][at])!=0 { return false } }
   _same_rows(_inside(block,steps),generated)
}

fn _existing(list block,int steps) int {
   mut int count=0
   for at in range(steps) { if int(block[0][at])>0 { count+=1 } }
   count+_inside(block,steps).len
}

fn _stage(dict track,int clip,list events,int steps) list {
   if events.len==0 || !tl.valid_notes(events) { return [] }
   for row in events { if int(row[0])+int(row[2])>steps { return [] } }
   def list block=tl.clip_block(track,clip)
   if block.len!=3 { return [] }
   def list grid=slice(block[0],0,tl.STEPS)
   for at in range(steps) { grid[at]=0 }
   mut list replacement=[]
   for row in events {
      replacement=replacement.append([int(row[0]),int(row[1]),int(row[2]),int(row[3])])
   }
   def list stored=block[2]
   for row in stored {
      if int(row[0])>=steps { replacement=replacement.append(row) }
   }
   if !tl.valid_notes(replacement,grid) { return [] }
   [grid,block[1],replacement]
}

@noinline
@effects(all)
fn _apply_many(dict s,list lanes,int clip,list batches,int steps) bool {
   if clip<0 || clip>=tl.PATTERNS || steps<1 || steps>tl.STEPS ||
   lanes.len==0 || lanes.len!=batches.len { return false }
   def dict doc=s.get("doc",{})
   if !tl.valid(doc) { return false }
   mut list changed=[]
   mut list staged=[]
   ;; Validate every lane before writing even one clip or history entry.
   for i in range(lanes.len) {
      def int lane=int(lanes[i])
      if lane<0 || lane>=tl.TRACKS || !is_list(batches[i]) { return false }
      def dict track=doc["tracks"][lane]
      def list rows=batches[i]
      def list replacement=_stage(track,clip,rows,steps)
      if replacement.len!=3 { return false }
      if !_matches(tl.clip_block(track,clip),rows,steps) {
         changed=changed.append(lane)
         staged=staged.append(replacement)
      }
   }
   if changed.len==0 { return true }
   ;; Do not combine a previous slider/edit transaction with this explicit
   ;; replacement. The normal session path owns the audio synchronization.
   if s.get("dirty",false) {
      session.flush(s)
      if s.get("dirty",false) { return false }
   }
   def str before=tl.encode(s["doc"])
   if before=="" { return false }
   def bool sync_before=s.get("sync",false)
   ;; Session replacement invalidates pending recorded row indices.
   ;; Keep independent held rows so a rollback can also restore them.
   def dict held_before={}
   def dict held=s.get("held",{})
   def list held_keys=dict_keys(held)
   for key in held_keys {
      def any row=held[key]
      if is_list(row) { held_before[key]=slice(row,0,row.len) }
      else { held_before[key]=row }
   }
   mut bool ok=true
   for i in range(changed.len) {
      if !session.set_clip_block(s,int(changed[i]),clip,staged[i]) {
         ok=false
         break
      }
   }
   if ok { ok=tl.encode(s["doc"])!="" }
   if !ok {
      s["doc"]=tl.decode(before)
      s["held"]=held_before
      s["dirty"]=false s["sync"]=sync_before
      return false
   }
   session.flush(s)
   !s.get("dirty",false)
}

@noinline
@effects(all)
fn apply(dict s,int lane,int clip,list events,int steps=32) bool {
   "Explicitly replace note onsets in the requested step span, retaining commands and later steps. One undoable session edit."
   _apply_many(s,[lane],clip,[events],steps)
}

@noinline
@effects(all)
fn apply_scene(dict s,int clip,list batches,int steps=32) bool {
   "Commit all six generated tracks to one bank in a single undo transaction. Invalid input changes nothing."
   if batches.len!=tl.TRACKS { return false }
   _apply_many(s,[0,1,2,3,4,5],clip,batches,steps)
}

fn _auto_role(dict track,int lane) int {
   def int patch=int(track.get("patch",0))
   if patch==0 || patch==9 { return 0 }
   if patch==1 || patch==2 || patch==4 { return 1 }
   if patch==3 || patch==5 || patch==10 { return 2 }
   if patch==6 { return 3 }
   if patch==7 { return 4 }
   def list defaults=[0,1,2,4,2,3]
   int(defaults[_clamp(lane,0,defaults.len-1)])
}

@noinline
fn scene_notes(dict doc,int seed,int key=0,int scale=0,int style=0,int density=2,int steps=32) list {
   "Generate one coherent arrangement of six role-aware note lists without editing the project."
   def list tracks=doc.get("tracks",[])
   if tracks.len!=tl.TRACKS { return [] }
   mut list batches=[]
   for lane in range(tl.TRACKS) {
      def dict track=tracks[lane]
      def int role=_auto_role(track,lane)
      def list events=notes(seed,key,scale,style,role,density,steps,lane)
      if int(track.get("patch",0))==9 {
         ;; A noise voice layers light percussion rather than doubling the
         ;; kick/snare part of the kit. Retain the same timing and seed.
         mut list texture=[]
         for row in events {
            if int(row[1])>=42 {
               texture=texture.append([int(row[0]),int(row[1]),int(row[2]),_clamp(int(row[3])-24,1,127)])
            }
         }
         if texture.len==0 { texture=texture.append([0,42,1,42]) }
         batches=batches.append(texture)
      } else { batches=batches.append(events) }
   }
   batches
}

@noinline
@effects(all)
fn _preview(list rows,int steps,int lane,int role,f64 z,str id="preview",f64 height=120.0,bool docked=false) {
   def list rect=gui.status_rect(id,"group","Generated note preview, track "+to_str(lane+1),
      to_str(rows.len)+" notes in "+to_str(steps)+" steps",gui.remaining_w(),height*z)
   if rect.len<4 { return }
   def f64 x=float(rect[0]),y=float(rect[1]),w=float(rect[2]),h=float(rect[3])
   mut bool hover=false
   if docked && rows.len>0 {
      def name=to_str(roles[role])+" pattern"
      _=gui.button_at(id=="preview" ? "dragResult" : id+"Drag","",rect,nil,false,false,false,"Drag "+name+" to a clip slot")
      _=gui.drag_source("daw_gen",{"rows":rows,"steps":steps},name)
      hover=gui.item_hovered()
      gui.tooltip("Drag to the timeline or launcher to replace the first "+to_str(steps)+" steps. Commands stay in place.")
   }
   gui.paint_rounded_rect(x,y,w,h,4.0*z,hover ? design.track_color(lane) : gui.theme_color("border"))
   gui.paint_rounded_rect(x+1.0,y+1.0,w-2.0,h-2.0,3.0*z,gui.theme_color("window"))
   if w<24.0*z || rows.len==0 { return }
   def f64 pad=6.0*z
   def f64 left=x+pad,top=y+pad,ww=w-pad*2.0,hh=h-pad*2.0
   mut int low=127,high=1
   for row in rows {
      def int pitch=int(row[1])
      if pitch<low { low=pitch }
      if pitch>high { high=pitch }
   }
   if role==0 { low=36 high=46 }
   for at in range(steps+1) {
      def f64 xx=left+ww*float(at)/float(steps)
      def list ink=gui.theme_color_alpha("border",at%4==0 ? 0.85 : 0.35)
      gui.paint_rect(xx,top,at%4==0 ? max(1.0,z) : 1.0,hh,ink)
   }
   def int pitch_span=_clamp(high-low+1,1,127)
   def f64 nh=min(8.0*z,max(2.0*z,hh/float(pitch_span)))
   def list accent=design.track_color(lane)
   def list surface=gui.theme_color("surface")
   for row in rows {
      def int at=int(row[0]),pitch=int(row[1]),length=int(row[2]),velocity=int(row[3])
      def f64 ratio=high==low ? 0.5 : float(high-pitch)/float(high-low)
      def f64 xx=left+ww*float(at)/float(steps)
      def f64 yy=top+ratio*(hh-nh)
      def f64 nw=max(1.0,ww*float(length)/float(steps)-1.0)
      def list ink=design.blend(surface,accent,0.42+0.58*float(velocity)/127.0)
      gui.paint_rect(xx,yy,nw,nh,ink)
   }
}

@noinline
@effects(all)
fn draw(dict s,f64 scale,bool docked=false) {
   "Compact deterministic generator for the selected track and pattern bank."
   gui.push_id("generate")
   def f64 z=max(0.5,scale)
   if !is_dict(s.get("generate_state")) { s["generate_state"]={} }
   def dict st=s["generate_state"]
   def int tool=gui.tab_strip("tool",["Pattern","Arpeggio"],_clamp(int(st.get("tool",0)),0,1))
   st["tool"]=tool
   if tool==1 { arp.draw(s,scale) gui.pop_id() return }
   def int lane=_clamp(int(s.get("track",0)),0,tl.TRACKS-1)
   def int clip=session.selected_clip(s,lane)
   def dict doc=s["doc"]
   def dict track=doc["tracks"][lane]
   def int count=_clamp(session.step_count(s),1,tl.STEPS)
   def list bank_names=["A","B","C","D"]
   def f64 width=gui.remaining_w()
   def bool wide=width>=530.0*z
   def bool compact=docked && wide
   if compact { gui.layout_row([165.0*z,0.0],8.0*z) }
   else { gui.text_colored("Generate music","accent") }
   def int scope=gui.combo_box("scope",compact ? "" : "Generate into",["Selected clip","Whole scene"],_clamp(int(st.get("scope",0)),0,1))
   def bool scene_mode=scope==1
   def str bank=to_str(bank_names[_clamp(clip,0,tl.PATTERNS-1)])
   mut str target=""
   if scene_mode { target="All 6 tracks / Pattern "+bank }
   else { target=to_str(track.get("name","Track"))+" / Pattern "+bank }
   if compact {
      gui.text_cell(target+"  ·  "+to_str(count)+" steps  ·  Drag preview to a slot")
      gui.finish_layout_row()
   } else {
      gui.text_colored(target+"  |  "+to_str(count)+" steps","text")
      gui.text_colored(docked ? "Drag the preview to a slot" : "Preview is local. Apply changes your notes.","text_dim")
   }
   def list role_choices=["Auto (track)","Drums","Bass","Chords","Arpeggio","Melody"]
   gui.spacing(1.0)
   def bool inline=compact && width>=855.0*z
   if inline { gui.layout_row([82.0*z,0.0,0.0,0.0,105.0*z,112.0*z,124.0*z],5.0*z) }
   elif wide { gui.layout_row([0.0,0.0,0.0,0.0],5.0*z) }
   else { gui.layout_row([0.0,0.0],5.0*z) }
   def int key=gui.combo_box("key","Key",keys,_clamp(int(st.get("key",9)),0,keys.len-1))
   def int scale_id=gui.combo_box("scale","Scale",scales,_clamp(int(st.get("scale",1)),0,scales.len-1))
   if !wide { gui.layout_row([0.0,0.0],5.0*z) }
   def int style=gui.combo_box("style","Style",styles,_clamp(int(st.get("style",0)),0,styles.len-1))
   mut int chosen=_clamp(int(st.get("role",0)),0,role_choices.len-1)
   if scene_mode {
      gui.begin_disabled(true)
      _=gui.combo_box("sceneRole","Role",["Auto per track"],0)
      gui.end_disabled()
   } else { chosen=gui.combo_box("role","Role",role_choices,chosen) }
   if !inline { _=gui.begin_columns([1.0,1.0,1.0],5.0*z) }
   mut int seed=gui.drag_int("seed","Seed",_clamp(int(st.get("seed",1)),0,999999),1.0,0,999999)
   if !inline { _=gui.next_column() }
   def int density=gui.combo_box("density","Density",_density_names,_clamp(int(st.get("density",2)),1,4)-1)+1
   if !inline { _=gui.next_column() gui.text_colored("Variation","text_dim") }
   if actions.button("next","dice","Next seed","Generate a different deterministic variation",0.0,26.0*z) {
      seed=(seed+1)%1000000
   }
   if inline { gui.finish_layout_row() } else { gui.end_columns() }
   def int role=chosen==0 ? _auto_role(track,lane) : chosen-1
   st["seed"]=seed st["key"]=key st["scale"]=scale_id st["style"]=style st["role"]=chosen st["density"]=density st["scope"]=scope
   mut list patches=[]
   if scene_mode {
      def list tracks=doc["tracks"]
      for i in range(tracks.len) {
         def dict t=tracks[i]
         patches=patches.append(int(t.get("patch",0)))
      }
   }
   def str signature=to_str([scope,seed,key,scale_id,style,role,density,count,patches])
   if to_str(st.get("signature",""))!=signature {
      if scene_mode { st["events"]=scene_notes(doc,seed,key,scale_id,style,density,count) }
      else { st["events"]=notes(seed,key,scale_id,style,role,density,count) }
      st["signature"]=signature
   }
   def list generated=st.get("events",[])
   mut bool usable=false
   mut int existing=0
   mut int total=0
   mut bool matches=false
   gui.spacing(1.0)
   if scene_mode {
      gui.text_colored(to_str(keys[key])+" "+to_str(scales[scale_id])+" | "+to_str(styles[style])+" | Seed "+to_str(seed),"text")
      gui.text_colored("Shared harmony, separate roles and existing instruments.","text_dim")
      usable=generated.len==tl.TRACKS
      matches=usable
      if usable {
         if wide { _=gui.begin_columns(2,7.0*z) }
         for i in range(tl.TRACKS) {
            def dict t=doc["tracks"][i]
            def list rows=generated[i]
            def int scene_role=_auto_role(t,i)
            def list old=tl.clip_block(t,clip)
            def bool unchanged=_matches(old,rows,count)
            def int n=old.len==3 ? _existing(old,count) : 0
            if old.len!=3 || rows.len==0 { usable=false }
            if !unchanged { existing+=n matches=false }
            total+=rows.len
            mut str label=to_str(t.get("name","Track"))+" · "+to_str(roles[scene_role])
            if int(t.get("patch",0))==9 { label=to_str(t.get("name","Track"))+" · Texture" }
            gui.text_colored(label+" | "+to_str(rows.len)+" new","text")
            _preview(rows,count,i,scene_role,z,"scenePreview"+to_str(i),48.0,docked)
            if unchanged { gui.text_colored("Already matches","ok") }
            elif n>0 { gui.text_colored(to_str(n)+" note onsets replaced","warn") }
            else { gui.text_colored("Empty step range","text_dim") }
            if wide && i<tl.TRACKS-1 { _=gui.next_column() }
         }
         if wide { gui.end_columns() }
      }
      gui.text_colored(to_str(total)+" generated notes across 6 tracks","text")
   } else {
      def list old=tl.clip_block(track,clip)
      usable=old.len==3 && generated.len>0
      if usable {
         existing=_existing(old,count)
         matches=_matches(old,generated,count)
      }
      total=generated.len
      def str role_name=to_str(roles[role])
      if !compact {
         gui.text_colored(role_name+" | "+to_str(total)+" notes | Seed "+to_str(seed),"text")
         if role!=0 { gui.text_colored(to_str(keys[key])+" "+to_str(scales[scale_id])+" | "+to_str(styles[style]),"text_dim") }
      }
      def f64 height=compact ? min(136.0,max(46.0,gui.remaining_h()/z-68.0)) : 120.0
      _preview(generated,count,lane,role,z,"preview",height,docked)
   }
   gui.spacing(1.0)
   mut int references=0
   def list bars=doc["bars"]
   for bar in bars { if int(bar[0])==clip { references+=1 } }
   if compact {
      def str changed=matches ? "Already matches" : (existing>0 ? "Replaces "+to_str(existing)+" notes" : "Empty range")
      def str linked=references>1 ? "  ·  "+to_str(references)+" linked bars" : ""
      gui.text_colored(to_str(total)+" notes  ·  "+changed+linked+"  ·  Commands stay",matches ? "ok" : (existing>0 ? "warn" : "text_dim"))
   } else {
      if references>0 {
         gui.text_colored("Bank shared by "+to_str(references)+" arrangement bar(s).","warn")
      }
      if count<tl.STEPS {
         gui.text_colored("Only the first "+to_str(count)+" steps are replaced.","text_dim")
         gui.text_colored("Later note onsets and all step commands stay.","text_dim")
      } else {
         gui.text_colored("Replaces all note onsets in this bank.","text_dim")
         gui.text_colored("Step commands stay.","text_dim")
      }
      if matches { gui.text_colored("Preview matches the current notes.","ok") }
      elif existing>0 { gui.text_colored("Replace "+to_str(existing)+" existing notes. Undo available.","warn") }
      else { gui.text_colored("Selected step range is empty.","text_dim") }
   }
   def bool in_session=s.get("session_mode",false)
   if in_session { gui.layout_row([0.0,0.0],6.0*z) }
   gui.begin_disabled(!usable || matches)
   mut str apply_label=existing>0 ? "Replace notes" : "Apply to clip"
   if scene_mode { apply_label=existing>0 ? "Replace scene" : "Apply scene" }
   if actions.button("apply","check",apply_label,"Commit preview to "+target+" as one undoable edit",0.0,30.0*z) {
      mut bool applied=false
      if scene_mode { applied=apply_scene(s,clip,generated,count) }
      else { applied=apply(s,lane,clip,generated,count) }
      if applied {
         s["message"]="Generated "+to_str(total)+" notes in "+target
         matches=true
      } else { s["message"]="Could not apply generated notes" }
   }
   gui.end_disabled()
   if in_session {
      gui.begin_disabled(!matches)
      def str launch_label=scene_mode ? "Launch scene" : "Launch clip"
      if actions.button("launch","play",launch_label,"Play the applied notes using Session transport",0.0,30.0*z) {
         if scene_mode { _=session.scene(s,clip) }
         else { _=session.launch(s,lane,clip) }
      }
      gui.end_disabled()
      gui.text_colored("Launch uses Session playback.","text_dim")
      gui.text_colored("Apply never starts audio.","text_dim")
   } else { gui.text_colored("Play applied notes with the transport.","text_dim") }
   gui.pop_id()
}
