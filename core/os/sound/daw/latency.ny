;; Delay compensation for the acyclic mixer graph. A strip has at most
;; four three-frame lookahead inserts. The longest path is 108 frames
;; (one voice, six tracks, a send and its return) before the master.
module core.os.sound.daw.latency(compile,align,lines,storage)
use core
use core.os.sound.daw.rack as rack
use core.tbuf (i64buf_load as gi,i64buf_store as si,f64buf_load as gf,f64buf_store as sf)

;; Each track has a voice input, a direct route, a delay send and eight
;; auxiliary sends. The last three lines align groups and the return.
def int lines=69
def int storage=rack.first+rack.stride*rack.slots*rack.channels

fn _cost(list chain) int {
   mut frames=0
   for fx in chain {
      if fx["kind"]==20 && !fx["bypass"] && fx["mix"]>0.0 { frames+=3 }
   }
   frames
}

fn _arrive(list times,int target,int frame) {
   if int(times[target])<frame { times[target]=frame }
}

fn compile(ptr p,int base,dict song,list order) int {
   ;; Nodes 0..5 are track inputs, 6..8 are groups and return, 9 is master.
   def times=[0,0,0,0,0,0,0,0,0,0]
   def outputs=[0,0,0,0,0,0,0,0,0]
   def tracks=song["tracks"]
   for lane in order {
      def int i=int(lane)
      def t=tracks[i]
      def local=_cost(t["voice_rack"])
      _arrive(times,i,local)
      def finish=int(times[i])+_cost(t["rack"])
      outputs[i]=finish
      def bus=int(t["group"])
      _arrive(times,bus==0 ? 9 : 5+bus,finish)
      if t["send"]>0.0 { _arrive(times,8,finish+_cost(t["send_rack"])) }
      for j in range(8) {
         if t["sends"][j]>0.0 { _arrive(times,j,finish) }
      }
   }
   for i in range(3) {
      def finish=int(times[6+i])+_cost(song["buses"][i])
      outputs[6+i]=finish
      _arrive(times,9,finish)
   }
   def main=int(times[9])
   if main==0 { return 0 }
   for i in range(6) {
      def t=tracks[i]
      def out=int(outputs[i])
      def bus=int(t["group"])
      def row=base+11*i
      si(p,row,int(times[i])-_cost(t["voice_rack"]))
      si(p,row+1,int(times[bus==0 ? 9 : 5+bus])-out)
      if t["send"]>0.0 { si(p,row+2,int(times[8])-out-_cost(t["send_rack"])) }
      for j in range(8) {
         if t["sends"][j]>0.0 { si(p,row+3+j,int(times[j])-out) }
      }
   }
   for i in range(3) { si(p,base+66+i,main-int(outputs[i+6])) }
   main
}

fn align(ptr e,ptr p,int base,int line,int cursor,f64 l,f64 r) {
   "Read a compensated pair into scratch words 94 and 95."
   def delay=gi(p,base+line)
   if delay<=0 { sf(e,94,l) sf(e,95,r) return }
   def start=storage+line*256
   def write=start+2*cursor
   def read=start+2*((cursor-delay)&127)
   sf(e,write,l) sf(e,write+1,r)
   sf(e,94,gf(e,read)) sf(e,95,gf(e,read+1))
}
