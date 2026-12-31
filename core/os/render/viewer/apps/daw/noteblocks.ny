;; Shared Session-mode step/track editing. The same complete clip is edited
;; by all note views; legacy cells retain their commands and explicit note
;; events retain duration and velocity. Ranges select notes by their onset.
module core.os.render.viewer.apps.daw.noteblocks(onsets,write,toggle,copy,paste,transform,velocity)
use core
use core.os.sound.daw.timeline as tl
use core.os.render.viewer.apps.daw.session as session

fn _blocks_valid_clip(int lane,int clip) bool {
   lane>=0 && lane<tl.TRACKS && clip>=0 && clip<tl.PATTERNS
}

fn onsets(dict track,int clip) list {
   "One list of MIDI pitches for each step, including both note stores."
   if clip<0 || clip>=tl.PATTERNS { return [] }
   mut list steps=[]
   def list cells=track["patterns"][clip]
   for i in range(tl.STEPS) {
      def int note=int(cells[i])
      steps=steps.append(note>0 ? [note] : [])
   }
   def list rows=tl.note_events(track,clip)
   for row in rows {
      def int step=int(row[0])
      def list prior=steps[step]
      steps[step]=prior.append(int(row[1]))
   }
   steps
}

fn write(dict s,int lane,int clip,int step,int pitch,int vel=100) bool {
   if !_blocks_valid_clip(lane,clip) || step<0 || step>=tl.STEPS || pitch<1 || pitch>127 || vel<1 || vel>127 { return false }
   def dict track=s["doc"]["tracks"][lane]
   if int(track["patterns"][clip][step])==pitch { return true }
   def list events=tl.note_events(track,clip)
   for row in events {
      if int(row[0])==step && int(row[1])==pitch { return true }
   }
   session.edit_note(s,lane,clip,-1,[step,pitch,1,vel])
}

fn toggle(dict s,int lane,int clip,int step,int pitch) bool {
   if !_blocks_valid_clip(lane,clip) || step<0 || step>=tl.STEPS || pitch<1 || pitch>127 { return false }
   def dict track=s["doc"]["tracks"][lane]
   def list data=tl.clip_block(track,clip)
   def list rows=data[2]
   mut list next=[]
   mut bool found=false
   if int(data[0][step])==pitch {
      data[0][step]=0
      found=true
   }
   for row in rows {
      if int(row[0])==step && int(row[1])==pitch { found=true }
      else { next=next.append(row) }
   }
   if !found { next=next.append([step,pitch,1,100]) }
   data[2]=next
   session.set_clip_block(s,lane,clip,data)
}

fn copy(dict track,int clip,int first,int width) list {
   def list data=tl.block(track,clip,first,width)
   if data.len!=2 { return [] }
   mut list rows=[]
   def list events=tl.note_events(track,clip)
   for row in events {
      def int at=int(row[0])
      if at>=first && at<first+width {
         rows=rows.append([at-first,int(row[1]),int(row[2]),int(row[3])])
      }
   }
   [data[0],data[1],rows]
}

fn paste(dict s,int lane,int clip,int first,list data) bool {
   if !_blocks_valid_clip(lane,clip) || data.len!=3 || !is_list(data[0]) || !is_list(data[1]) || !is_list(data[2]) { return false }
   def int width=data[0].len
   if width<1 || first<0 || first+width>tl.STEPS || data[1].len!=width { return false }
   def dict track=s["doc"]["tracks"][lane]
   def list full=tl.clip_block(track,clip)
   for i in range(width) {
      full[0][first+i]=data[0][i]
      full[1][first+i]=data[1][i]
   }
   mut list rows=[]
   def list existing=full[2]
   for row in existing {
      def int at=int(row[0])
      if at<first || at>=first+width { rows=rows.append(row) }
   }
   def list incoming=data[2]
   for row in incoming {
      if !is_list(row) || row.len!=4 { return false }
      for value in row { if !is_int(value) { return false } }
      def int at=int(row[0])
      if at<0 || at>=width || first+at+int(row[2])>tl.STEPS { return false }
      rows=rows.append([first+at,int(row[1]),int(row[2]),int(row[3])])
   }
   full[2]=rows
   session.set_clip_block(s,lane,clip,full)
}

fn transform(dict s,int lane,int clip,int first,int width,str op,int amount=0) bool {
   if !_blocks_valid_clip(lane,clip) || (op!="clear" && op!="transpose" && op!="reverse" && op!="rotate") { return false }
   def dict track=s["doc"]["tracks"][lane]
   def list data=copy(track,clip,first,width)
   if data.len!=3 { return false }
   mut list notes=[],commands=[],rows=[]
   for i in range(width) {
      mut int index=i
      if op=="reverse" { index=width-1-i }
      elif op=="rotate" { index=(i+width-amount%width)%width }
      mut int pitch=int(data[0][index])
      if op=="transpose" && pitch>0 {
         pitch+=amount
         if pitch<1 || pitch>127 { return false }
      }
      notes=notes.append(op=="clear" ? 0 : pitch)
      commands=commands.append(op=="clear" ? 0 : int(data[1][index]))
   }
   if op!="clear" {
      def list events=data[2]
      for row in events {
         mut int at=int(row[0]),pitch=int(row[1])
         if op=="reverse" { at=width-1-at }
         elif op=="rotate" { at=(at+width+amount%width)%width }
         elif op=="transpose" { pitch+=amount }
         if pitch<1 || pitch>127 { return false }
         rows=rows.append([at,pitch,int(row[2]),int(row[3])])
      }
   }
   paste(s,lane,clip,first,[notes,commands,rows])
}

fn velocity(dict s,int lane,int clip,int step,int value) bool {
   if !_blocks_valid_clip(lane,clip) || step<0 || step>=tl.STEPS || value<1 || value>127 { return false }
   def dict track=s["doc"]["tracks"][lane]
   def list data=tl.clip_block(track,clip)
   mut list rows=[]
   def list events=data[2]
   for row in events {
      if int(row[0])==step { rows=rows.append([step,int(row[1]),int(row[2]),value]) }
      else { rows=rows.append(row) }
   }
   data[2]=rows
   if int(data[0][step])>0 && int(data[1][step])<512 {
      data[1][step]=tl.command(1,int(float(value)*100.0/127.0+0.5))
   }
   session.set_clip_block(s,lane,clip,data)
}
