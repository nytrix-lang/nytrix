;; Sample clock and stereo block renderer shared by the device worker and
;; offline exports. Only the producer compiles documents or decodes assets.
module core.os.sound.daw.engine(create,release,submit,process,command,session_transport,arrangement_transport,note,mpe_note,mpe_expression,mpe_reset,soundfont_cc,soundfont_bend,soundfont_pressure,soundfont_key_pressure,soundfont_reset,launch,launch_scene,clip_state,jump,position,play_cell,peak,track_peak,midi_output,midi_event,POLY_VOICES,LIVE_VOICES,PLAY,PAUSE,STOP,RESTART)
use core
use core.os.sound.daw.curves as curves
use core.os.sound.daw.latency as latency
use core.os.sound.daw.rack as rack
use core.os.atomic as atom
use core.os.sound.daw.exchange as exchange
use core.os.sound.daw.plan as plan
use core.os.sound.daw.timeline as tl
use core.os.sound.daw.voices as voice
use core.os.sound.daw.soundfont as sf
use core.os.sound.daw.plugin.notes as notes
use core.os.sound.daw.plugin.trackbuffer as trackbuf
use core.math.simd (ctz64)
use core.tbuf (f32buf_store,i64buf_load as get_i,i64buf_store as put_i,f64buf_load as get_f,f64buf_store as put_f)

def int delay_base=latency.storage+latency.lines*256
def int POLY_VOICES=voice.poly_slots
def int LIVE_VOICES=voice.total_slots

;; Monotonic sample clock, next deadline, six held masks, six render masks,
;; six touched rack masks, six live-key masks, then fixed note records
;; (deadline, pitch/flags, start time).
def int poly_live=20
def int poly_header=26
def int poly_words=poly_header+tl.TRACKS*POLY_VOICES*3

;; A SoundFont lane has 32 independent sequencer channels, one legacy
;; channel, one ordinary live channel and sixteen MPE member channels.
;; Its private scratch is rendered in spans of at most 64 stereo frames.
def int sf_legacy=32
def int sf_live_channel=33
def int sf_member=34
def int sf_domains=17
def int sf_chunk=64
def int sf_live_words=sf_domains*128

;; Source identity, active synth, and whether audio is unmuted after panic.
def int sf_header=18
def int sf_ranges=sf_header+tl.TRACKS*sf_live_words
def int sf_scratch=sf_ranges+tl.TRACKS*16
def int sf_words=sf_scratch+tl.TRACKS*sf_chunk

;; Member voice IDs occupy event words above the ordinary MIDI note range.
def int member_note=1048576
def int expression=16777216
def int reset_expression=8388608

;; Above the largest possible existing expression event (96 semitones).
def int sf_control=134217728

;; A single queue word carries six three-bit clip choices and a transport
;; action. This range lies above all member notes and below reset_expression.
def int session_command=4194304

;; Separate stop/restart opcode clears live overrides on returning to song.
def int arrangement_command=32
def int session_mode_word=62
def int PLAY=1
def int PAUSE=2
def int STOP=3
def int RESTART=4

fn release(ptr e) {
   "Join the device worker first."
   if !e { return }
   plan.release(load64(e,0)) plan.release(load64(e,8))
   exchange.release(load64(e,16))
   exchange.release(load64(e,480))
   free(e)
}

fn create(int hz=48000) ptr {
   if hz!=44100 && hz!=48000 && hz!=96000 { return 0 }
   def int bytes=8*(delay_base+hz*2+16*6+poly_words+sf_words)
   def ptr e=zalloc(bytes)
   if !e { return 0 }
   store64(e,plan.create(),0) store64(e,plan.create(),8)
   store64(e,exchange.create(),16)
   store64(e,exchange.create(),480)
   if !load64(e,480) || !load64(e,0) || !load64(e,8) || !load64(e,16) { release(e) return 0 }
   put_i(e,3,hz)
   atom.atomic_store(e,0,256)
   atom.atomic_store(e,0,264)
   atom.atomic_store(e,-1,272)
   e
}

fn submit(ptr e,dict song) int {
   "Publish an immutable plan. Zero means retry when a slot retires, -1 rejects invalid data."
   if !e { return -1 }
   def ptr q=load64(e,16)
   def int slot=exchange.acquire(q)
   if slot<0 { return 0 }
   def ptr p=load64(e,8*slot)
   ;; With the retired slot acquired, the other slot cannot retire until
   ;; we publish again. Its source descriptors may safely be retained.
   def ptr previous=load64(e,8*(1-slot))
   if !plan.compile(p,song,get_i(e,3),previous) { _=exchange.abandon(q,slot) return -1 }
   if !exchange.publish(q,slot) { _=exchange.abandon(q,slot) return -1 }
   plan.frames(p)
}

fn position(ptr e) int { int(atom.atomic_load(e,256)) }

fn play_cell(ptr e) int { int(atom.atomic_load(e,272)) }

fn track_peak(ptr e,int index) int {
   if !e || index<0 || index>=tl.TRACKS { return 0 }
   int(atom.atomic_load(e,280+8*index))
}

fn peak(ptr e) int { int(atom.atomic_load(e,264)) }

fn command(ptr e,int code) bool {
   e && code>=PLAY && code<=RESTART && exchange.push(load64(e,16),code)
}

fn session_transport(ptr e,list clips,int action) bool {
   "Atomically set session clips (-1 is silent) with a transport command."
   if !e || clips.len!=tl.TRACKS || action<PLAY || action>RESTART { return false }
   mut int packed=action<<18
   for lane in range(tl.TRACKS) {
      def int clip=int(clips[lane])
      if clip< -1 || clip>=tl.PATTERNS { return false }
      packed=packed|((clip+1)<<(lane*3))
   }
   exchange.push(load64(e,16),session_command+packed)
}

fn arrangement_transport(ptr e,int action=STOP) bool {
   "Atomically stop or restart in arrangement mode, clearing session lane overrides."
   e && (action==STOP || action==RESTART) && exchange.push(load64(e,16),arrangement_command+action)
}

fn note(ptr e,int track,int midi,int velocity=100) bool {
   if !e || track<0 || track>=tl.TRACKS || midi<1 || midi>127 || velocity<0 || velocity>127 { return false }
   exchange.push(load64(e,16),65536+track*16384+midi*128+velocity)
}

fn mpe_note(ptr e,int track,int channel,int midi,int velocity) bool {
   e && track>=0 && track<tl.TRACKS && channel>=0 && channel<=15 &&
   midi>=1 && midi<=127 && velocity>=0 && velocity<=127 &&
   exchange.push(load64(e,16),member_note+channel*131072+track*16384+midi*128+velocity)
}

fn mpe_expression(ptr e,int channel,int control,int value,int semitones=48) bool {
   "Member pitch bend is 14 bit. Pressure and CC74 slide are 7 bit."
   e && channel>=0 && channel<=15 && control>=0 && control<=2 && semitones>=1 && semitones<=96 &&
   value>=0 && value<=(control==0 ? 16383 : 127) &&
   exchange.push(load64(e,16),expression+semitones*1048576+channel*65536+control*16384+value)
}

fn mpe_reset(ptr e) bool { e && exchange.push(load64(e,16),reset_expression) }

fn _sf_control(ptr e,int lane,int member,int kind,int value) bool {
   e && lane>=0 && lane<tl.TRACKS && member>= -1 && member<16 &&
   exchange.push(load64(e,16),sf_control+(kind<<22)+(lane<<19)+((member+1)<<14)+value)
}

fn soundfont_cc(ptr e,int lane,int controller,int value,int member=-1) bool {
   "Queue a MIDI controller on a SoundFont audition channel."
   controller>=0 && controller<=127 && value>=0 && value<=127 &&
   _sf_control(e,lane,member,0,(controller<<7)|value)
}

fn soundfont_bend(ptr e,int lane,int value,int member=-1) bool {
   value>=0 && value<=16383 && _sf_control(e,lane,member,1,value)
}

fn soundfont_pressure(ptr e,int lane,int value,int member=-1) bool {
   value>=0 && value<=127 && _sf_control(e,lane,member,2,value)
}

fn soundfont_key_pressure(ptr e,int lane,int pitch,int value,int member=-1) bool {
   pitch>=1 && pitch<=127 && value>=0 && value<=127 &&
   _sf_control(e,lane,member,3,(pitch<<7)|value)
}

fn soundfont_reset(ptr e,int lane,int member=-1) bool {
   "Panic/reset one audition domain, or all live domains with -2. Sequencer channels are unaffected."
   if member!= -2 { return _sf_control(e,lane,member,4,0) }
   e && lane>=0 && lane<tl.TRACKS &&
   exchange.push(load64(e,16),sf_control+(4<<22)+(lane<<19)+(31<<14))
}

fn launch(ptr e,int track,int pattern) bool {
   "Queue a pattern for the next bar. Minus one releases the lane to the arrangement."
   if !e || track<0 || track>=tl.TRACKS || pattern< -1 || pattern>=tl.PATTERNS { return false }
   exchange.push(load64(e,16),256+track*8+pattern+1)
}

fn launch_scene(ptr e,int pattern) bool {
   "One queue slot for all lanes, including an atomic return to the arrangement."
   e && pattern>= -1 && pattern<tl.PATTERNS && exchange.push(load64(e,16),320+pattern+1)
}

fn clip_state(ptr e,int track) int {
   "Low byte is the active one-based pattern. The high byte holds a pending choice plus one."
   if !e || track<0 || track>=tl.TRACKS { return 0 }
   int(atom.atomic_load(e,328+track*8))
}

fn jump(ptr e,int bar) bool {
   e && bar>=0 && bar<tl.BARS && exchange.push(load64(e,16),128+bar)
}

fn midi_output(ptr e,bool enable) bool {
   "Enable arrangement notes on a separate audio-to-control ring."
   e && exchange.push(load64(e,16),enable ? 16 : 17)
}

fn midi_event(ptr e) int {
   "Return channel * 16384 + pitch * 128 + velocity. -1 means empty, -2 requests all notes off."
   if !e { return -1 }
   def ptr queue=load64(e,480)
   if int(atom.atomic_exchange(e,0,488))!=0 {
      mut n=0
      while n<255 && exchange.pop(queue)>=0 { n+=1 }
      return -2
   }
   exchange.pop(queue)
}

fn _emit(ptr e,int lane,int pitch,int velocity) {
   if !exchange.push(load64(e,480),lane*16384+pitch*128+velocity) { atom.atomic_store(e,1,488) }
}

@inline
fn _poly_meta(ptr e) int { delay_base+2*get_i(e,3)+96 }

@inline
fn _sf_meta(ptr e) int { _poly_meta(e)+poly_words }

@inline
fn _sf_current(ptr e,int lane) ptr { load64(e,8*(_sf_meta(e)+6+lane)) }

@inline
fn _sf_live_key(int base,int lane,int channel,int pitch) int {
   base+sf_header+lane*sf_live_words+channel*128+pitch
}

@inline
fn _sf_pcm(ptr e,int base,int lane) ptr { ptr_add(e,8*(base+sf_scratch+lane*sf_chunk)) }

fn _sf_reset_domain(ptr e,int base,int lane,ptr h,int domain) {
   def int ch=sf_live_channel+domain
   _=sf.all_sounds_off(h,ch)
   _=sf.cc(h,121,0,ch) _=sf.cc(h,64,0,ch) _=sf.cc(h,66,0,ch)
   _=sf.pitch_bend(h,8192,ch) _=sf.pressure(h,0,ch) _=sf.cc(h,74,64,ch)
   if domain>0 { put_i(e,base+sf_ranges+lane*16+domain-1,0) }
   memset(ptr_add(e,8*_sf_live_key(base,lane,domain,0)),0,128*8)
}

@inline
fn _sf_on(ptr e,int lane,ptr h,int pitch,int velocity,int channel) bool {
   if !sf.note_on(h,pitch,velocity,channel) { return false }
   put_i(e,_sf_meta(e)+12+lane,1)
   true
}

fn _sf_reset_lane(ptr e,int base,int lane,ptr h) {
   put_i(e,base+12+lane,0)
   if h {
      mut int ch=0
      while ch<sf.CHANNELS { _=sf.all_sounds_off(h,ch) ch+=1 }
      _sf_reset_domain(e,base,lane,h,0)
      ;; FluidSynth renders internally in blocks. Discard its remaining
      ;; pre-panic samples so a later audition cannot replay a stale tail.
      _=sf.render(h,_sf_pcm(e,base,lane),sf_chunk)
   }
   memset(ptr_add(e,8*(base+sf_header+lane*sf_live_words)),0,sf_live_words*8)
}

fn _sf_expression(ptr e,int base,int lane,ptr h,int channel,int control,int raw,int semitones) {
   def int ch=sf_member+channel
   if control==0 {
      def int at=base+sf_ranges+lane*16+channel
      if get_i(e,at)!=semitones {
         _=sf.pitch_sensitivity(h,semitones,ch)
         put_i(e,at,semitones)
      }
      _=sf.pitch_bend(h,raw,ch)
   } elif control==1 { _=sf.pressure(h,raw,ch) }
   else { _=sf.cc(h,74,raw,ch) }
}

fn _sf_reset_members(ptr e,int base,int lane,ptr h) {
   mut int channel=0
   while channel<16 {
      _sf_reset_domain(e,base,lane,h,channel+1)
      channel+=1
   }
}

fn _sf_live_event(ptr e,int lane,ptr h,int channel,int pitch,int velocity) {
   def int base=_sf_meta(e)
   def int at=_sf_live_key(base,lane,channel,pitch)
   def int ch=channel>0 ? sf_member+channel-1 : sf_live_channel
   def int held=get_i(e,at)
   if velocity==0 {
      if held>0 {
         if held==1 { _=sf.note_off(h,pitch,ch) }
         put_i(e,at,held-1)
      }
      return
   }
   if held==0 {
      if channel>0 {
         mut int control=0
         while control<3 {
            def int stored=get_i(e,_member_raw(e,channel-1)+control)
            if stored>0 {
               def int code=stored-1
               _sf_expression(e,base,lane,h,channel-1,control,code&16383,code>>20)
            }
            control+=1
         }
      }
      if !_sf_on(e,lane,h,pitch,velocity,ch) { return }
   }
   if held<65535 { put_i(e,at,held+1) }
}

fn _sf_controller(ptr e,int code) {
   def int kind=code>>22,lane=(code>>19)&7,domain=(code>>14)&31,data=code&16383
   if lane>=tl.TRACKS { return }
   def ptr h=_sf_current(e,lane)
   if !h { return }
   if kind==4 {
      if domain==31 {
         _sf_reset_domain(e,_sf_meta(e),lane,h,0)
         _sf_reset_members(e,_sf_meta(e),lane,h)
      } elif domain<sf_domains { _sf_reset_domain(e,_sf_meta(e),lane,h,domain) }
      return
   }
   if domain>=sf_domains { return }
   def int ch=sf_live_channel+domain
   if kind==0 {
      def int cc=data>>7
      _=sf.cc(h,cc,data&127,ch)
      if cc==120 || cc==123 {
         memset(ptr_add(e,8*_sf_live_key(_sf_meta(e),lane,domain,0)),0,128*8)
      }
      if cc==121 && domain>0 { put_i(e,_sf_meta(e)+sf_ranges+lane*16+domain-1,0) }
   } elif kind==1 { _=sf.pitch_bend(h,data,ch) }
   elif kind==2 { _=sf.pressure(h,data,ch) }
   elif kind==3 { _=sf.key_pressure(h,data>>7,data&127,ch) }
}

@inline
fn _poly_record(int meta,int lane,int slot) int { meta+poly_header+(lane*POLY_VOICES+slot)*3 }

@inline
fn _poly_id(int lane,int slot) int { 16384+lane*POLY_VOICES+slot }

fn _poly_midi_held(ptr e,int meta,int lane,int pitch) bool {
   mut int mask=get_i(e,meta+2+lane)
   while mask!=0 {
      def int slot=ctz64(mask)
      def int word=get_i(e,_poly_record(meta,lane,slot)+1)
      if (word&255)==pitch && (word&256)!=0 { return true }
      mask=mask&(mask-1)
   }
   false
}

fn _poly_end(ptr e,int meta,int lane,int slot,ptr instrument,int sample,bool early) {
   def int at=_poly_record(meta,lane,slot)
   def int word=get_i(e,at+1)
   def int pitch=word&255
   if pitch==0 { return }
   put_i(e,meta+2+lane,get_i(e,meta+2+lane)&~(1<<slot))
   put_i(e,at,0) put_i(e,at+1,0)
   if (word&256)!=0 && get_i(e,70+lane)!=pitch && !_poly_midi_held(e,meta,lane,pitch) {
      _emit(e,lane,pitch,0)
   }
   if (word&512)!=0 && instrument && notes.lane(instrument)==lane {
      notes.add(instrument,sample,1,_poly_id(lane,slot),0,pitch,0.0)
   }
   if (word&1024)!=0 {
      def ptr h=_sf_current(e,lane)
      if h { _=sf.note_off(h,pitch,slot) }
   } elif early && (word&512)==0 {
      def int v=voice.first(lane,voice.slots+slot)
      def int age=get_i(e,v+1)
      if get_i(e,v)>0 && age<get_i(e,v+2) { put_i(e,v+2,age) }
   }
}

fn _poly_release_lane(ptr e,int meta,int lane,ptr instrument,int sample,bool early=true) {
   mut int mask=get_i(e,meta+2+lane)
   while mask!=0 {
      _poly_end(e,meta,lane,ctz64(mask),instrument,sample,early)
      mask=mask&(mask-1)
   }
   ;; A MIDI output toggle can have cleared the external bookkeeping while
   ;; leaving an internal voice running. Release those too on transport stop.
   if early {
      mask=get_i(e,meta+8+lane)&~get_i(e,meta+poly_live+lane)
      while mask!=0 {
         def int v=voice.first(lane,voice.slots+ctz64(mask))
         def int age=get_i(e,v+1)
         if get_i(e,v)>0 && age<get_i(e,v+2) { put_i(e,v+2,age) }
         mask=mask&(mask-1)
      }
   }
}

fn _poly_due(ptr e,int meta,int now,ptr instrument,int sample) {
   mut int next=0
   mut int lane=0
   while lane<tl.TRACKS {
      mut int mask=get_i(e,meta+2+lane)
      while mask!=0 {
         def int slot=ctz64(mask)
         def int deadline=get_i(e,_poly_record(meta,lane,slot))
         if deadline<=now { _poly_end(e,meta,lane,slot,instrument,sample,false) }
         elif next==0 || deadline<next { next=deadline }
         mask=mask&(mask-1)
      }
      lane+=1
   }
   put_i(e,meta+1,next)
}

fn _poly_slot(ptr e,int meta,int lane) int {
   def int scheduled=get_i(e,meta+2+lane)
   def int held=scheduled|get_i(e,meta+poly_live+lane)
   mut int slot=0
   mut int released= -1
   mut int oldest=0
   mut int oldest_time=0
   while slot<POLY_VOICES {
      if (held&(1<<slot))==0 {
         if get_i(e,voice.first(lane,voice.slots+slot))==0 { return slot }
         if released<0 { released=slot }
      } elif scheduled==0 || (scheduled&(1<<slot))!=0 {
         def int began=get_i(e,_poly_record(meta,lane,slot)+2)
         if oldest_time==0 || began<oldest_time { oldest=slot oldest_time=began }
      }
      slot+=1
   }
   released>=0 ? released : oldest
}

fn _poly_start(ptr e,ptr p,int meta,int lane,int pitch,int gate,int velocity,int now,ptr instrument,int sample) {
   def int slot=_poly_slot(e,meta,lane)
   def int at=_poly_record(meta,lane,slot)
   def int bit=1<<slot
   if (get_i(e,meta+2+lane)&bit)!=0 { _poly_end(e,meta,lane,slot,instrument,sample,true) }
   put_i(e,meta+poly_live+lane,get_i(e,meta+poly_live+lane)&~bit)
   def bool external=instrument && notes.lane(instrument)==lane
   def ptr h=_sf_current(e,lane)
   def bool outbound=get_i(e,31)>0 && get_f(p,plan.track(lane)+1)>0.0
   if outbound && get_i(e,70+lane)!=pitch && !_poly_midi_held(e,meta,lane,pitch) {
      _emit(e,lane,pitch,velocity)
   }
   if external { notes.add(instrument,sample,0,_poly_id(lane,slot),0,pitch,float(velocity)/127.0) }
   elif h { _=_sf_on(e,lane,h,pitch,velocity,slot) }
   else {
      voice.start_poly(e,p,lane,slot,pitch,gate,float(velocity)/127.0)
      put_i(e,meta+8+lane,get_i(e,meta+8+lane)|bit)
      put_i(e,meta+14+lane,get_i(e,meta+14+lane)|bit)
   }
   def int deadline=now+gate
   put_i(e,at,deadline)
   put_i(e,at+1,pitch|(outbound ? 256 : 0)|(external ? 512 : 0)|(h && !external ? 1024 : 0))
   put_i(e,at+2,now+1)
   put_i(e,meta+2+lane,get_i(e,meta+2+lane)|bit)
   def int next=get_i(e,meta+1)
   if next==0 || deadline<next { put_i(e,meta+1,deadline) }
}

fn _reset_poly_state(ptr e,int meta) {
   ;; Avoid clearing unused polyphonic delay buffers on the audio thread.
   ;; Zero the rack code words; rack.run resets a slot on its next use.
   mut int lane=0
   while lane<tl.TRACKS {
      mut int mask=get_i(e,meta+14+lane)
      while mask!=0 {
         def int slot=voice.slots+ctz64(mask)
         put_i(e,voice.first(lane,slot),0)
         def int strip=rack.voice_strip(lane,slot)
         mut int j=0
         while j<rack.slots {
            put_i(e,rack.first+(strip*rack.slots+j)*rack.stride,0)
            j+=1
         }
         mask=mask&(mask-1)
      }
      lane+=1
   }
   memset(ptr_add(e,meta*8),0,poly_words*8)
}

fn _live_slot(ptr e,int meta,int lane) int {
   ;; Audition borrows unused sequencer slots, never stealing a held
   ;; sequencer note. At capacity the legacy ring remains the fallback.
   def int held=get_i(e,meta+2+lane)|get_i(e,meta+poly_live+lane)
   mut int slot=0
   mut int tail= -1
   while slot<POLY_VOICES {
      if (held&(1<<slot))==0 {
         if get_i(e,voice.first(lane,voice.slots+slot))==0 { return slot }
         if tail<0 { tail=slot }
      }
      slot+=1
   }
   tail
}

fn _legacy_busy(ptr e,int lane) bool {
   mut int slot=0
   while slot<voice.slots {
      if get_i(e,voice.first(lane,slot))==0 { return false }
      slot+=1
   }
   true
}

fn _end_note(ptr e,int lane,bool outbound,ptr instrument,int sample) {
   def int pitch=get_i(e,70+lane)
   if pitch!=0 {
      if outbound && !_poly_midi_held(e,_poly_meta(e),lane,pitch) { _emit(e,lane,pitch,0) }
      if instrument && notes.lane(instrument)==lane { notes.add(instrument,sample,1,8192,0,pitch,0.0) }
      def ptr h=_sf_current(e,lane)
      if h { _=sf.note_off(h,pitch,sf_legacy) }
      put_i(e,70+lane,0) put_i(e,22+lane,0)
   }
}

fn _sf_adopt(ptr e,ptr p,ptr instrument) int {
   def int base=_sf_meta(e)
   def int meta=_poly_meta(e)
   mut int mask=0,lane=0
   while lane<tl.TRACKS {
      def ptr source=plan.sf_resource(p,lane)
      def ptr desired=instrument && notes.lane(instrument)==lane ? 0 : plan.sf_handle(source)
      def ptr old=load64(e,8*(base+lane))
      def ptr active=_sf_current(e,lane)
      if source!=old || desired!=active {
         ;; The previous plan was already retired by exchange.consume.
         ;; Never dereference old/active here unless the new plan retains
         ;; the same resource. Clear the lane's event state before adoption.
         store64(e,0,8*(base+6+lane))
         _end_note(e,lane,get_i(e,31)>0,instrument,0)
         _poly_release_lane(e,meta,lane,instrument,0)
         ;; A changed resource is a freshly loaded, silent synth. Only
         ;; a retained source entering/leaving the native instrument route
         ;; needs a native reset here.
         def ptr reset=source==old ? plan.sf_handle(source) : 0
         _sf_reset_lane(e,base,lane,reset)
         if reset { _sf_reset_members(e,base,lane,reset) }
         if rack.has_time(p) {
            rack.reset_strip_time(e,p,lane)
            rack.reset_strip_time(e,p,rack.sends+lane)
         }
         memset(ptr_add(e,8*(base+sf_ranges+lane*16)),0,16*8)
         ;; Do not let a dormant oscillator/sample voice reappear when
         ;; switching back from the SoundFont (or the other way round).
         mut int j=0
         while j<voice.total_slots {
            put_i(e,voice.first(lane,j),0)
            def int strip=rack.voice_strip(lane,j)
            mut int k=0
            while k<rack.slots {
               put_i(e,rack.first+(strip*rack.slots+k)*rack.stride,0)
               k+=1
            }
            j+=1
         }
         put_i(e,16+lane,0)
         put_i(e,meta+8+lane,0) put_i(e,meta+14+lane,0) put_i(e,meta+poly_live+lane,0)
         store64(e,source,8*(base+lane))
         store64(e,desired,8*(base+6+lane))
      }
      if desired { mask=mask|(1<<lane) }
      lane+=1
   }
   mask
}

fn _sf_midi_disconnect(ptr e,int meta,int lane,bool outbound) int {
   ;; Changing the MIDI output port must not cut SoundFont gates. Drop
   ;; only the outbound references, retaining the actual note deadlines.
   mut int next=0
   mut int mask=get_i(e,meta+2+lane)
   while mask!=0 {
      def int slot=ctz64(mask)
      def int at=_poly_record(meta,lane,slot)
      def int word=get_i(e,at+1)
      if (word&256)!=0 {
         put_i(e,at+1,word&~256)
         def int pitch=word&255
         if outbound && get_i(e,70+lane)!=pitch && !_poly_midi_held(e,meta,lane,pitch) { _emit(e,lane,pitch,0) }
      }
      def int deadline=get_i(e,at)
      if next==0 || deadline<next { next=deadline }
      mask=mask&(mask-1)
   }
   def int pitch=get_i(e,70+lane)
   if outbound && pitch>0 { _emit(e,lane,pitch,0) }
   next
}

fn _silence(ptr e,ptr instrument,int sample,bool early=true) {
   mut lane=0
   def bool outbound=get_i(e,31)>0
   def int meta=_poly_meta(e)
   mut int next=0
   while lane<6 {
      if !early && _sf_current(e,lane) {
         def int due=_sf_midi_disconnect(e,meta,lane,outbound)
         if due>0 && (next==0 || due<next) { next=due }
      } else {
         _end_note(e,lane,outbound,instrument,sample)
         _poly_release_lane(e,meta,lane,instrument,sample,early)
      }
      lane+=1
   }
   put_i(e,meta+1,next)
   if instrument { notes.add(instrument,sample,2,-1,-1,-1,0.0) }
}

fn _member_values(ptr e,int channel) int { delay_base+2*get_i(e,3)+3*channel }

fn _member_raw(ptr e,int channel) int { _member_values(e,channel)+48 }

fn _express(ptr e,int code,ptr instrument) {
   def int channel=(code>>16)&15
   def int control=(code>>14)&3
   def int raw=code&16383
   def int semitones=code>>20
   ;; Store a frequency ratio minus one so zeroed storage means no bend.
   def f64 value=control==0 ? __flt_pow(2.0,float(raw-8192)*float(semitones)/98304.0)-1.0 : float(raw)/127.0
   put_f(e,_member_values(e,channel)+control,value)
   put_i(e,_member_raw(e,channel)+control,code+1)
   if instrument { notes.expression(instrument,control,channel,raw,semitones) }
   mut track=0
   def int meta=_poly_meta(e)
   def int base=_sf_meta(e)
   while track<tl.TRACKS {
      def ptr h=_sf_current(e,track)
      if h { _sf_expression(e,base,track,h,channel,control,raw,semitones) }
      mut j=0
      while j<voice.slots {
         def int v=voice.first(track,j)
         if get_i(e,v)>0 && get_i(e,v+28)==channel+1 { put_f(e,v+29+control,value) }
         j+=1
      }
      mut int mask=get_i(e,meta+poly_live+track)
      while mask!=0 {
         def int v=voice.first(track,voice.slots+ctz64(mask))
         if get_i(e,v)>0 && get_i(e,v+28)==channel+1 { put_f(e,v+29+control,value) }
         mask=mask&(mask-1)
      }
      track+=1
   }
}

fn _note_event(ptr e,ptr p,int track,int channel,int pitch,int velocity,ptr instrument) {
   if instrument && notes.lane(instrument)==track {
      def int note_channel=channel>0 ? channel-1 : 0
      def int id=pitch+note_channel*128+(channel>0 ? 128 : 0)
      notes.add(instrument,0,velocity>0 ? 0 : 1,id,note_channel,pitch,float(velocity)/127.0)
      if velocity>0 && channel>0 {
         mut int control=0
         while control<3 {
            def int stored=get_i(e,_member_raw(e,note_channel)+control)
            if stored>0 {
               def int code=stored-1
               notes.expression(instrument,control,note_channel,code&16383,code>>20,pitch,id)
            }
            control+=1
         }
      }
      return
   }
   def ptr h=_sf_current(e,track)
   if h { _sf_live_event(e,track,h,channel,pitch,velocity) return }
   if velocity>0 {
      def int meta=_poly_meta(e)
      def int slot=_legacy_busy(e,track) ? _live_slot(e,meta,track) : -1
      mut int v=voice.first(track,get_i(e,16+track))
      if slot>=0 {
         voice.start_poly(e,p,track,slot,pitch,2147483647,float(velocity)/127.0,false)
         v=voice.first(track,voice.slots+slot)
         def int bit=1<<slot
         put_i(e,meta+poly_live+track,get_i(e,meta+poly_live+track)|bit)
         put_i(e,meta+8+track,get_i(e,meta+8+track)|bit)
         put_i(e,meta+14+track,get_i(e,meta+14+track)|bit)
         put_i(e,_poly_record(meta,track,slot)+2,get_i(e,meta)+1)
      } else {
         voice.start(e,p,track,pitch,2147483647,float(velocity)/127.0)
      }
      if channel>0 {
         put_i(e,v+28,channel)
         memcpy(ptr_add(e,(v+29)*8),ptr_add(e,_member_values(e,channel-1)*8),24)
      }
      return
   }
   mut j=0
   while j<voice.slots {
      def int v=voice.first(track,j)
      if get_i(e,v)==pitch && get_i(e,v+28)==channel {
         if get_i(e,v+2)==2147483647 { put_i(e,v+2,get_i(e,v+1)) }
         put_i(e,v+28,0)
      }
      j+=1
   }
   def int meta=_poly_meta(e)
   mut int mask=get_i(e,meta+poly_live+track)
   while mask!=0 {
      def int slot=ctz64(mask)
      def int v=voice.first(track,voice.slots+slot)
      if get_i(e,v)==pitch && get_i(e,v+28)==channel {
         if get_i(e,v+2)==2147483647 { put_i(e,v+2,get_i(e,v+1)) }
         put_i(e,v+28,0)
         put_i(e,meta+poly_live+track,get_i(e,meta+poly_live+track)&~(1<<slot))
      }
      mask=mask&(mask-1)
   }
}

fn _events(ptr e,ptr p,ptr q,ptr instrument) {
   ;; Bound work even if a producer fills the queue while it is drained.
   mut i=0
   while i<255 {
      mut int code=exchange.pop(q)
      i+=1
      if code<0 { break }
      if code>=sf_control {
         _sf_controller(e,code-sf_control)
         continue
      }
      if code>=expression {
         _express(e,code-expression,instrument)
         continue
      }
      if code==reset_expression {
         memset(ptr_add(e,_member_values(e,0)*8),0,32*24)
         mut int lane=0
         while lane<tl.TRACKS {
            def ptr h=_sf_current(e,lane)
            if h { _sf_reset_members(e,_sf_meta(e),lane,h) }
            lane+=1
         }
         continue
      }
      def bool arrangement_event=code==arrangement_command+STOP || code==arrangement_command+RESTART
      if arrangement_event { code-=arrangement_command }
      def bool session_event=code>=session_command && code<session_command+(5<<18)
      mut int session_choices=0
      if session_event {
         session_choices=code-session_command
         code=session_choices>>18
      }
      if code>=member_note {
         def int note=code-member_note
         _note_event(e,p,(note>>14)&7,(note>>17)+1,(note>>7)&127,note&127,instrument)
         continue
      }
      if code==16 || code==17 {
         _silence(e,instrument,0,false)
         put_i(e,31,code==16 ? 1 : 0)
         continue
      }
      if code==STOP || code==RESTART || code==PAUSE || (code>=128 && code<136) { _silence(e,instrument,0) }
      if code==STOP || code==RESTART {
         mut int lane=0
         while lane<tl.TRACKS {
            def ptr h=_sf_current(e,lane)
            if h {
               _sf_reset_lane(e,_sf_meta(e),lane,h)
               _sf_reset_members(e,_sf_meta(e),lane,h)
            }
            lane+=1
         }
         put_i(e,4,0) put_i(e,5,0) put_i(e,7,0)
         memset(ptr_add(e,64),0,184)
         _reset_poly_state(e,_poly_meta(e))
         ;; The legacy state and mixer history retain their exact reset
         ;; semantics. Extra voice racks are reset lazily by code word.
         memset(ptr_add(e,512),0,(rack.legacy_voice_end-64)*8)
         memset(ptr_add(e,rack.first*8),0,rack.legacy_channels*rack.slots*rack.stride*8)
         memset(ptr_add(e,latency.storage*8),0,(_poly_meta(e)-latency.storage)*8)
      }
      if arrangement_event {
         put_i(e,session_mode_word,0)
         mut lane=0
         while lane<tl.TRACKS {
            put_i(e,100+lane,0) put_i(e,106+lane,0)
            lane+=1
         }
      }
      if session_event {
         ;; This word lives before the voice-state clear at byte 512.
         put_i(e,session_mode_word,1)
         mut lane=0
         while lane<tl.TRACKS {
            put_i(e,100+lane,(session_choices>>(lane*3))&7)
            put_i(e,106+lane,0)
            lane+=1
         }
      }
      if code>=320 && code<=320+tl.PATTERNS {
         mut lane=0
         while lane<tl.TRACKS {
            put_i(e,106+lane,code-320+1)
            lane+=1
         }
         put_i(e,6,1)
      } elif code>=256 && code<256+tl.TRACKS*8 {
         put_i(e,106+((code-256)>>3),(code&7)+1)
         put_i(e,6,1)
      } elif code>=128 && code<128+tl.BARS {
         def int bar=code-128
         if bar<get_i(p,14) {
            def int step=get_i(p,6+bar)
            if rack.has_time(p) { rack.reset_time(e,p) }
            put_i(e,4,plan.at(p,step)) put_i(e,5,step) put_i(e,6,1)
         }
      } elif code<65536 { put_i(e,6,code==PLAY || code==RESTART ? 1 : 0) }
      else {
         _note_event(e,p,(code-65536)>>14,0,(code>>7)&127,code&127,instrument)
      }
   }
}

fn _step(ptr e,ptr p,int step,ptr instrument,int sample,int meta,int now) {
   def cell=plan.cell(p,step)
   def span=plan.at(p,step+1)-plan.at(p,step)
   mut track=0
   while track<tl.TRACKS {
      def int a=plan.track(track)
      def column=cell%tl.STEPS
      def int queued=get_i(e,106+track)
      if column==0 && queued>0 {
         if queued-1!=get_i(e,100+track) {
            _poly_release_lane(e,meta,track,instrument,sample)
         }
         if get_i(e,session_mode_word)>0 && queued-1!=get_i(e,100+track) {
            _end_note(e,track,get_i(e,31)>0,instrument,sample)
         }
         put_i(e,100+track,queued-1)
         put_i(e,106+track,0)
      }
      def int clip=get_i(e,100+track)
      if clip==0 && get_i(e,session_mode_word)>0 { track+=1 continue }
      def int source=clip>0 ? (clip-1)*tl.STEPS+column : cell
      def int word=get_i(p,a+32+source)
      def int midi=word&127
      if midi>0 {
         def patch=get_i(p,a)
         def cmd=word>>7
         def gate=cmd>=512 ? span*(cmd-512)/100 : (patch==5 ? span*6 : (patch==7 ? span*3 : span))
         def velocity=cmd>=256 && cmd<512 ? float(cmd-256)*0.01 : 1.0
         if velocity>0.0 {
            def bool external=instrument && notes.lane(instrument)==track
            def bool outbound=get_i(e,31)>0 && get_f(p,a+1)>0.0
            def ptr h=_sf_current(e,track)
            if !external && !h { voice.start(e,p,track,midi,gate,velocity) }
            if external || outbound || h {
               _end_note(e,track,get_i(e,31)>0,instrument,sample)
               if external { notes.add(instrument,sample,0,8192,0,midi,velocity) }
               elif h {
                  def int amount=int(velocity*127.0+0.5)
                  _=_sf_on(e,track,h,midi,amount>127 ? 127 : (amount<1 ? 1 : amount),sf_legacy)
               }
               if outbound && !_poly_midi_held(e,meta,track,midi) { _emit(e,track,midi,int(velocity*127.0+0.5)) }
               put_i(e,70+track,midi) put_i(e,22+track,h && gate<1 ? 1 : gate)
            }
         }
      }
      def int events=plan.poly_count(p,track,source)
      mut int event=0
      while event<events {
         def int row=plan.poly_event(p,track,source,event)
         def int gate=plan.poly_gate(p,step,(row>>7)&63)
         if gate>0 { _poly_start(e,p,meta,track,row&127,gate,row>>13,now,instrument,sample) }
         event+=1
      }
      track+=1
   }
}

fn _pcm(f64 x) int {
   if x>=1.0 { return 32767 }
   if x<= -1.0 { return -32768 }
   int(x*32767.0)
}

fn process(ptr e,ptr out,int frames,bool loop=true,bool floating=false,ptr instrument=0,ptr transport=0,ptr tracks=0) bool {
   "Write interleaved stereo S16 or unquantized float samples for offline mastering. A single consumer owns all voice state."
   if !e || !out || frames<1 || frames>8192 || (instrument && frames>512) || (tracks && frames!=trackbuf.frames) { return false }
   def ptr q=load64(e,16)
   def int old=exchange.active(q)
   def int slot=exchange.consume(q)
   def ptr p=load64(e,slot*8)
   def int length=plan.frames(p)
   if length<=0 { memset(out,0,frames*(floating ? 8 : 4)) return false }
   if slot!=old {
      rack.adopt(e,p)
      ;; Re-seek by absolute sample position on a tempo or loop edit.
      def int pos=get_i(e,4)%length
      mut next=0
      while plan.at(p,next)<pos { next+=1 }
      put_i(e,4,pos) put_i(e,5,next)
   }
   if instrument { notes.reset(instrument) }
   def int sfmask=_sf_adopt(e,p,instrument)
   def int sfbase=_sf_meta(e)
   _events(e,p,q,instrument)
   def int meta=_poly_meta(e)
   mut int now=get_i(e,meta)
   if get_i(e,4)>=length && get_i(e,6)==1 { put_i(e,4,0) put_i(e,5,0) }
   mut int frame=get_i(e,4)
   mut int step=get_i(e,5)
   mut int playing=get_i(e,6)
   ;; Clock for creative time effects. Words 124–125 are before the voice
   ;; state; STOP/RESTART resets them along with existing rack state.
   def bool timed=rack.has_time(p)
   mut int beat_frames=timed ? plan.beat_frames(p,step-1) : 0
   mut f64 beat=timed ? get_f(e,124) : 0.0
   if timed && get_i(e,125)==0 { beat=plan.beat_at(p,step-1,frame) }
   mut int delay=get_i(e,7)
   def int rate=get_i(e,3)
   ;; One second of history. Crossfade between fixed taps for ten ms
   ;; instead of shortening the ring or pitching a tail during a drag.
   def int send_length=get_i(p,4)
   def f64 feedback=get_f(p,5)
   mut int tap=get_i(e,8)
   mut int target=get_i(e,9)
   mut int fade=get_i(e,10)
   def int duration=rate/100
   if tap==0 { tap=send_length target=tap }
   if fade==0 && tap!=send_length { target=send_length fade=duration }
   def f64 master=get_f(p,2)*0.62
   def f64 song_scale=1.0/float(length-1)
   memset(ptr_add(e,640),0,tl.TRACKS*8)
   def options=get_i(p,799)
   def aux=(options&1)!=0
   def keyed=(options&2)!=0
   def outbound=get_i(e,31)>0
   def compensate=get_i(p,15)>0
   mut int instrument_lane= -1
   mut ptr instrument_gains=0
   if instrument {
      instrument_lane=notes.lane(instrument)
      instrument_gains=notes.gains(instrument)
   }
   mut int cursor=get_i(e,11)
   mut high=0.0
   mut int sf_remaining=0,sf_read=0
   mut i=0
   while i<frames {
      def int due=get_i(e,meta+1)
      if due>0 && now>=due { _poly_due(e,meta,now,instrument,i) }
      if outbound || instrument || sfmask!=0 {
         mut int lane=0
         if !outbound && sfmask==0 { lane=instrument_lane }
         while lane<tl.TRACKS {
            def remaining=get_i(e,22+lane)
            if remaining==1 { _end_note(e,lane,outbound,instrument,i) }
            elif remaining>1 { put_i(e,22+lane,remaining-1) }
            if !outbound && sfmask==0 { break }
            lane+=1
         }
      }
      def int sample_position=playing==1 ? frame+1 : 0
      if transport { store32(transport,sample_position,4*i) }
      if tracks { trackbuf.write_clock(tracks,i,sample_position) }
      if playing==1 && frame==plan.at(p,step) { _step(e,p,step,instrument,i,meta,now) step+=1 }
      if timed && playing==1 {
         beat_frames=plan.beat_frames(p,step-1)
         beat=plan.beat_at(p,step-1,frame)
      }
      if sfmask!=0 && sf_remaining==0 {
         ;; Render only up to the next event or the end of this callback.
         ;; In particular, never generate ahead of a live command waiting
         ;; for the next block. FluidSynth's own internal quantum remains.
         mut int span=frames-i<sf_chunk ? frames-i : sf_chunk
         if playing==1 {
            def int until=plan.at(p,step)-frame
            if until>0 && until<span { span=until }
         }
         def int deadline=get_i(e,meta+1)-now
         if deadline>0 && deadline<span { span=deadline }
         mut int pending=sfmask
         while pending!=0 {
            def int lane=ctz64(pending)
            def int gate=get_i(e,22+lane)
            if gate>0 && gate<span { span=gate }
            pending=pending&(pending-1)
         }
         pending=sfmask
         while pending!=0 {
            def int lane=ctz64(pending)
            if !sf.render(_sf_current(e,lane),_sf_pcm(e,sfbase,lane),span) { return false }
            pending=pending&(pending-1)
         }
         sf_remaining=span sf_read=0
      }
      mut left,right,send_l,send_r=0.0,0.0,0.0,0.0
      mut al,ar,bl,br=0.0,0.0,0.0,0.0
      ;; Lanes 48..59 hold same-frame stereo sends. Key detectors use
      ;; 86..91 for this frame and 118..123 for the previous one.
      if aux { memset(ptr_add(e,384),0,96) }
      mut index=0
      while index<tl.TRACKS {
         def int t=aux ? get_i(p,plan.routing+index*10) : index
         def int row=plan.routing+t*10
         def int a=plan.track(t)
         def line=11*t
         mut l,r=0.0,0.0
         if get_i(p,a)==13 {
            if (sfmask&(1<<t))!=0 && get_i(e,sfbase+12+t)!=0 {
               def ptr pcm=_sf_pcm(e,sfbase,t)
               l=load32_f32(pcm,sf_read*8) r=load32_f32(pcm,sf_read*8+4)
            }
         } else {
            def int voice_id=rack.voices+t*voice.slots
            def individual=get_i(p,rack.base+voice_id*24)>0
            mut j=0
            while j<voice.slots {
               def int v=voice.first(t,j)
               def active=get_i(e,v)>0
               if active { voice.render(e,p,a,v,plan.modulation_at(t)) }
               if individual {
                  ;; Continue feeding silence after note-off so inserts ring out.
                  rack.run(e,p,voice_id+j,active ? get_f(e,v+16) : 0.0,active ? get_f(e,v+17) : 0.0,float(rate))
                  l+=get_f(e,96) r+=get_f(e,97)
               } elif active { l+=get_f(e,v+16) r+=get_f(e,v+17) }
               j+=1
            }
            def int prior=get_i(e,meta+8+t)
            mut int poly=prior,keep=prior
            while poly!=0 {
               def int slot=ctz64(poly)
               def int v=voice.first(t,voice.slots+slot)
               def bool active=get_i(e,v)>0
               if active { voice.render(e,p,a,v,plan.modulation_at(t)) }
               if individual {
                  rack.run(e,p,rack.voice_strip(t,voice.slots+slot),active ? get_f(e,v+16) : 0.0,active ? get_f(e,v+17) : 0.0,float(rate))
                  l+=get_f(e,96) r+=get_f(e,97)
               } elif active {
                  l+=get_f(e,v+16) r+=get_f(e,v+17)
               }
               if get_i(e,v)==0 {
                  def int bit=1<<slot
                  def int held=get_i(e,meta+poly_live+t)
                  if (held&bit)!=0 { put_i(e,meta+poly_live+t,held&~bit) }
                  if !individual { keep=keep&~bit }
               }
               poly=poly&(poly-1)
            }
            if keep!=prior { put_i(e,meta+8+t,keep) }
         }
         if compensate {
            latency.align(e,p,plan.lines,line,cursor,l,r)
            l=get_f(e,94) r=get_f(e,95)
         }
         if tracks {
            def ptr delayed=trackbuf.exchange_sample(tracks,t,i,l,r)
            l=load32_f32(delayed) r=load32_f32(delayed,4)
         }
         if aux { l+=get_f(e,48+2*t) r+=get_f(e,49+2*t) }
         if get_i(p,rack.base+t*24)>0 {
            rack.run(e,p,t,l,r,float(rate),beat_frames,beat)
            l=get_f(e,96) r=get_f(e,97)
         }
         l*=get_f(p,a+18) r*=get_f(p,a+18)
         def pre_l=l
         def pre_r=r
         mut pan=get_f(p,a+2)
         def depth=get_f(p,a+27)
         if depth>0.0 {
            def phase=get_f(e,112+t)
            pan+=depth*__flt_sin(6.283185307179586*phase)
            if pan>1.0 { pan=1.0 } elif pan< -1.0 { pan= -1.0 }
            mut f64 next=phase+get_f(p,a+28)
            if next>=1.0 { next-=1.0 }
            put_f(e,112+t,next)
         }
         ;; Smooth manual fader changes independently of sample-accurate
         ;; automation. Pre-fader sends still see the unmodulated signal.
         def f64 fader=get_f(e,64+t)+(get_f(p,a+1)-get_f(e,64+t))*0.01
         put_f(e,64+t,fader)
         def int envelope=get_i(p,a+29)
         def f64 gain=envelope>0 ? fader*curves.evaluate(p,envelope,float(frame)*song_scale) : fader
         def f64 left_gain=gain*(pan>0.0 ? 1.0-pan : 1.0)
         def f64 right_gain=gain*(pan<0.0 ? 1.0+pan : 1.0)
         if t==instrument_lane {
            store32_f32(instrument_gains,tracks ? 1.0 : left_gain*master,8*i)
            store32_f32(instrument_gains,tracks ? 1.0 : right_gain*master,8*i+4)
         }
         l*=left_gain r*=right_gain
         mut level=get_f(e,80+t)
         if l>level { level=l } elif l< -level { level= -l }
         if r>level { level=r } elif r< -level { level= -r }
         put_f(e,80+t,level)
         if keyed {
            def abs_l=l<0.0 ? -l : l
            def abs_r=r<0.0 ? -r : r
            def f64 detector=abs_l>abs_r ? abs_l : abs_r
            put_f(e,86+t,detector)
            put_f(e,rack.keys+t,0.5*(l+r))
         }
         def int bus=get_i(p,a+17)
         mut direct_l,direct_r=l,r
         if compensate {
            latency.align(e,p,plan.lines,line+1,cursor,l,r)
            direct_l=get_f(e,94) direct_r=get_f(e,95)
         }
         if bus==1 { al+=direct_l ar+=direct_r }
         elif bus==2 { bl+=direct_l br+=direct_r }
         else { left+=direct_l right+=direct_r }
         def pre=get_i(p,a+19)>0
         def int mask=aux ? get_i(p,row+1) : 0
         def f64 from_l=pre ? pre_l : l
         def f64 from_r=pre ? pre_r : r
         if mask!=0 {
            mut j=0
            while j<8 {
               if (mask & (1<<j))!=0 {
                  def level=get_f(p,row+2+j)
                  mut x,y=from_l*level,from_r*level
                  if compensate {
                     latency.align(e,p,plan.lines,line+3+j,cursor,x,y)
                     x=get_f(e,94) y=get_f(e,95)
                  }
                  if j==6 { al+=x ar+=y }
                  elif j==7 { bl+=x br+=y }
                  else {
                     put_f(e,48+2*j,get_f(e,48+2*j)+x)
                     put_f(e,49+2*j,get_f(e,49+2*j)+y)
                  }
               }
               j+=1
            }
         }
         def f64 send=get_f(p,a+4)
         mut f64 sl=from_l*send
         mut f64 sr=from_r*send
         if get_i(p,rack.base+(rack.sends+t)*24)>0 {
            rack.run(e,p,rack.sends+t,sl,sr,float(rate),beat_frames,beat)
            sl=get_f(e,96) sr=get_f(e,97)
         }
         if compensate {
            latency.align(e,p,plan.lines,line+2,cursor,sl,sr)
            sl=get_f(e,94) sr=get_f(e,95)
         }
         send_l+=sl send_r+=sr
         index+=1
      }
      def int read=delay_base+2*(delay<tap ? delay+rate-tap : delay-tap)
      mut dl=get_f(e,read)
      mut dr=get_f(e,read+1)
      if fade>0 {
         def int other=delay_base+2*(delay<target ? delay+rate-target : delay-target)
         def f64 w=(1.0+duration-fade)/duration
         dl+=(get_f(e,other)-dl)*w
         dr+=(get_f(e,other+1)-dr)*w
         fade-=1
         if fade==0 { tap=target }
      }
      def int d=delay_base+2*delay
      put_f(e,d,send_l+dr*feedback) put_f(e,d+1,send_r+dl*feedback)
      delay+=1
      if delay>=rate { delay=0 }
      rack.run(e,p,6,al,ar,float(rate),beat_frames,beat)
      if compensate {
         latency.align(e,p,plan.lines,66,cursor,get_f(e,96),get_f(e,97))
         left+=get_f(e,94) right+=get_f(e,95)
      } else { left+=get_f(e,96) right+=get_f(e,97) }
      rack.run(e,p,7,bl,br,float(rate),beat_frames,beat)
      if compensate {
         latency.align(e,p,plan.lines,67,cursor,get_f(e,96),get_f(e,97))
         left+=get_f(e,94) right+=get_f(e,95)
      } else { left+=get_f(e,96) right+=get_f(e,97) }
      rack.run(e,p,8,dl,dr,float(rate),beat_frames,beat)
      if compensate {
         latency.align(e,p,plan.lines,68,cursor,get_f(e,96),get_f(e,97))
         left+=get_f(e,94) right+=get_f(e,95)
      } else { left+=get_f(e,96) right+=get_f(e,97) }
      cursor=(cursor+1)&127
      rack.run(e,p,9,left,right,float(rate),beat_frames,beat)
      if keyed {
         memcpy(ptr_add(e,944),ptr_add(e,688),48)
         memcpy(ptr_add(e,8*(rack.keys+6)),ptr_add(e,8*rack.keys),48)
      }
      left=get_f(e,96)*master right=get_f(e,97)*master
      if left>high { high=left } elif left< -high { high= -left }
      if right>high { high=right } elif right< -high { high= -right }
      if floating { f32buf_store(out,2*i,left) f32buf_store(out,2*i+1,right) }
      else { store16(out,_pcm(left),i*4) store16(out,_pcm(right),i*4+2) }
      if playing==1 {
         frame+=1
         if frame==length {
            if loop { frame=0 step=0 }
            else { playing=0 _silence(e,instrument,i) }
         }
      }
      i+=1
      now+=1
      if timed && beat_frames>0 { beat+=1.0/float(beat_frames) }
      if sf_remaining>0 { sf_remaining-=1 sf_read+=1 }
   }
   put_i(e,meta,now)
   put_f(e,124,beat) put_i(e,125,beat_frames)
   put_i(e,11,cursor)
   put_i(e,8,tap) put_i(e,9,target) put_i(e,10,fade)
   put_i(e,4,frame) put_i(e,5,step) put_i(e,6,playing) put_i(e,7,delay)
   def cell=playing==1 && step>0 ? plan.cell(p,step-1) : -1
   mut meter=0
   while meter<tl.TRACKS {
      atom.atomic_store(e,int(get_f(e,80+meter)*32767.0),280+8*meter)
      atom.atomic_store(e,get_i(e,100+meter)+256*get_i(e,106+meter),328+meter*8)
      meter+=1
   }
   atom.atomic_store(e,cell,272)
   atom.atomic_store(e,frame,256)
   atom.atomic_store(e,int(high*32767.0),264)
   true
}
