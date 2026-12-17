;; Sample clock and stereo block renderer shared by the device worker and
;; offline exports. Only the producer compiles documents or decodes assets.
module core.os.sound.daw.engine(create,release,submit,process,command,note,mpe_note,mpe_expression,mpe_reset,launch,launch_scene,clip_state,jump,position,play_cell,peak,track_peak,midi_output,midi_event,PLAY,PAUSE,STOP,RESTART)
use core
use core.os.sound.daw.curves as curves
use core.os.sound.daw.latency as latency
use core.os.sound.daw.rack as rack
use core.os.atomic as atom
use core.os.sound.daw.exchange as exchange
use core.os.sound.daw.plan as plan
use core.os.sound.daw.timeline as tl
use core.os.sound.daw.voices as voice
use core.os.sound.daw.plugin.notes as notes
use core.os.sound.daw.plugin.track_buffer as trackbuf
use core.tbuf (f32buf_store,i64buf_load as get_i,i64buf_store as put_i,f64buf_load as get_f,f64buf_store as put_f)

def int delay_base=latency.storage+latency.lines*256

;; Member voice IDs occupy event words above the ordinary MIDI note range.
def int member_note=1048576
def int expression=16777216
def int reset_expression=8388608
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
   def int bytes=8*(delay_base+hz*2+16*6)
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
   if !plan.compile(p,song,get_i(e,3)) { _=exchange.abandon(q,slot) return -1 }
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

fn _end_note(ptr e,int lane,bool outbound,ptr instrument,int sample) {
   def int pitch=get_i(e,70+lane)
   if pitch!=0 {
      if outbound { _emit(e,lane,pitch,0) }
      if instrument && notes.lane(instrument)==lane { notes.add(instrument,sample,1,8192,0,pitch,0.0) }
      put_i(e,70+lane,0) put_i(e,22+lane,0)
   }
}

fn _silence(ptr e,ptr instrument,int sample) {
   mut lane=0
   def bool outbound=get_i(e,31)>0
   while lane<6 { _end_note(e,lane,outbound,instrument,sample) lane+=1 }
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
   while track<tl.TRACKS {
      mut j=0
      while j<voice.slots {
         def int v=voice.first(track,j)
         if get_i(e,v)>0 && get_i(e,v+28)==channel+1 { put_f(e,v+29+control,value) }
         j+=1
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
   if velocity>0 {
      def int v=voice.first(track,get_i(e,16+track))
      voice.start(e,p,track,pitch,2147483647,float(velocity)/127.0)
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
}

fn _events(ptr e,ptr p,ptr q,ptr instrument) {
   ;; Bound work even if a producer fills the queue while it is drained.
   mut i=0
   while i<255 {
      def int code=exchange.pop(q)
      i+=1
      if code<0 { break }
      if code>=expression {
         _express(e,code-expression,instrument)
         continue
      }
      if code==reset_expression {
         memset(ptr_add(e,_member_values(e,0)*8),0,32*24)
         continue
      }
      if code>=member_note {
         def int note=code-member_note
         _note_event(e,p,(note>>14)&7,(note>>17)+1,(note>>7)&127,note&127,instrument)
         continue
      }
      if code==16 || code==17 {
         _silence(e,instrument,0)
         put_i(e,31,code==16 ? 1 : 0)
         continue
      }
      if code==STOP || code==RESTART || code==PAUSE || (code>=128 && code<136) { _silence(e,instrument,0) }
      if code==STOP || code==RESTART {
         put_i(e,4,0) put_i(e,5,0) put_i(e,7,0)
         memset(ptr_add(e,64),0,184)
         def int clear_bytes=8*(delay_base-64+get_i(e,3)*2+16*6)
         memset(ptr_add(e,512),0,clear_bytes)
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
            put_i(e,4,plan.at(p,step)) put_i(e,5,step) put_i(e,6,1)
         }
      } elif code<65536 { put_i(e,6,code==PLAY || code==RESTART ? 1 : 0) }
      else {
         _note_event(e,p,(code-65536)>>14,0,(code>>7)&127,code&127,instrument)
      }
   }
}

fn _step(ptr e,ptr p,int step,ptr instrument,int sample) {
   def cell=plan.cell(p,step)
   def span=plan.at(p,step+1)-plan.at(p,step)
   mut track=0
   while track<tl.TRACKS {
      def int a=plan.track(track)
      def column=cell%tl.STEPS
      def int queued=get_i(e,106+track)
      if column==0 && queued>0 {
         put_i(e,100+track,queued-1)
         put_i(e,106+track,0)
      }
      def int clip=get_i(e,100+track)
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
            if !external { voice.start(e,p,track,midi,gate,velocity) }
            if external || outbound {
               _end_note(e,track,get_i(e,31)>0,instrument,sample)
               if external { notes.add(instrument,sample,0,8192,0,midi,velocity) }
               if outbound { _emit(e,track,midi,int(velocity*127.0+0.5)) }
               put_i(e,70+track,midi) put_i(e,22+track,gate)
            }
         }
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
      ;; Re-seek by absolute sample position on a tempo or loop edit.
      def int pos=get_i(e,4)%length
      mut next=0
      while plan.at(p,next)<pos { next+=1 }
      put_i(e,4,pos) put_i(e,5,next)
   }
   if instrument { notes.reset(instrument) }
   _events(e,p,q,instrument)
   if get_i(e,4)>=length && get_i(e,6)==1 { put_i(e,4,0) put_i(e,5,0) }
   mut int frame=get_i(e,4)
   mut int step=get_i(e,5)
   mut int playing=get_i(e,6)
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
   mut i=0
   while i<frames {
      if outbound || instrument {
         mut int lane=0
         if !outbound { lane=instrument_lane }
         while lane<tl.TRACKS {
            def remaining=get_i(e,22+lane)
            if remaining==1 { _end_note(e,lane,outbound,instrument,i) }
            elif remaining>1 { put_i(e,22+lane,remaining-1) }
            if !outbound { break }
            lane+=1
         }
      }
      def int sample_position=playing==1 ? frame+1 : 0
      if transport { store32(transport,sample_position,4*i) }
      if tracks { trackbuf.write_clock(tracks,i,sample_position) }
      if playing==1 && frame==plan.at(p,step) { _step(e,p,step,instrument,i) step+=1 }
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
            rack.run(e,p,t,l,r,float(rate))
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
            rack.run(e,p,rack.sends+t,sl,sr,float(rate))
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
      rack.run(e,p,6,al,ar,float(rate))
      if compensate {
         latency.align(e,p,plan.lines,66,cursor,get_f(e,96),get_f(e,97))
         left+=get_f(e,94) right+=get_f(e,95)
      } else { left+=get_f(e,96) right+=get_f(e,97) }
      rack.run(e,p,7,bl,br,float(rate))
      if compensate {
         latency.align(e,p,plan.lines,67,cursor,get_f(e,96),get_f(e,97))
         left+=get_f(e,94) right+=get_f(e,95)
      } else { left+=get_f(e,96) right+=get_f(e,97) }
      rack.run(e,p,8,dl,dr,float(rate))
      if compensate {
         latency.align(e,p,plan.lines,68,cursor,get_f(e,96),get_f(e,97))
         left+=get_f(e,94) right+=get_f(e,95)
      } else { left+=get_f(e,96) right+=get_f(e,97) }
      cursor=(cursor+1)&127
      rack.run(e,p,9,left,right,float(rate))
      if keyed { memcpy(ptr_add(e,944),ptr_add(e,688),48) }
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
   }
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
