;; Single UI producer and single plug-in worker consumer. Audio never
;; touches a device descriptor or allocates storage for packet delivery.
module core.os.sound.daw.plugin.ump_queue(create,send,reset,capture,event_capacity)
use core
use core.os.atomic as atom
use core.os.sound.ump as packet

def int capacity=128
def int event_capacity=256
def int packets=288

fn create() ptr { zalloc(packets+capacity*16) }

fn send(ptr queue,list words) bool {
   if !queue || !packet.valid(words) { return false }
   def int write=int(atom.atomic_load(queue,0))
   if write-int(atom.atomic_load(queue,8))>=capacity { return false }
   def ptr slot=ptr_add(queue,packets+(write&(capacity-1))*16)
   memset(slot,0,16)
   packet.write_words(slot,words)
   atom.atomic_store(queue,write+1,0)
   true
}

fn reset(ptr queue) {
   if queue { atom.atomic_store(queue,1,16) }
}

fn _event(ptr dst) {
   memset(dst,0,40)
   store32(dst,36) store16(dst,12,10)
}

fn capture(ptr queue,ptr output) int {
   if !queue { return 0 }
   def int write=int(atom.atomic_load(queue,0))
   if int(atom.atomic_exchange(queue,0,16))!=0 {
      mut int count=0
      mut int channel=0
      while channel<256 {
         if load8(queue,32+channel)!=0 {
            def ptr dst=ptr_add(output,40*count)
            _event(dst)
            store32(dst,0x20b07800|((channel>>4)<<24)|((channel&15)<<16),20)
            store8(queue,0,32+channel)
            count+=1
         }
         channel+=1
      }
      atom.atomic_store(queue,write,8)
      return count
   }
   def int read=int(atom.atomic_load(queue,8))
   def int count=write-read
   mut int i=0
   while i<count {
      def ptr dst=ptr_add(output,40*i)
      def ptr src=ptr_add(queue,packets+((read+i)&(capacity-1))*16)
      def int first=load32(src)
      def int kind=(first>>28)&15
      if kind==2 || kind==4 {
         def int channel=((first>>20)&240)|((first>>16)&15)
         store8(queue,1,32+channel)
      }
      _event(dst)
      memcpy(ptr_add(dst,20),src,16)
      i+=1
   }
   if count>0 { atom.atomic_store(queue,write,8) }
   count
}
