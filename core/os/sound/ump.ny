;; Universal MIDI Packet framing. Words use the native byte order at the
;; ALSA RawMIDI and CLAP boundaries.
module core.os.sound.ump(word_count,valid,write_words,legacy)
use core

fn word_count(int header_word) int {
   def int format=(header_word>>28)&15
   ;; The packet format nibble fixes packet width, including reserved types.
   if format<=2 || format==6 || format==7 { return 1 }
   if format<=4 || format<=10 && format>=8 { return 2 }
   if format==11 || format==12 { return 3 }
   4
}

fn valid(any words) bool {
   if !is_list(words) || words.len<1 || words.len>4 { return false }
   for item in words {
      if !is_int(item) || item<0 || item>0xffffffff { return false }
   }
   words.len==word_count(int(words[0]))
}

fn write_words(ptr destination,list words) {
   for i in range(words.len) { store32(destination,int(words[i]),4*i) }
}

fn legacy(list bytes) list {
   "Converts one legacy MIDI message into group-zero UMP packets."
   if bytes.len==0 { return [] }
   def int status=int(bytes[0])
   if status>=128 && status!=240 && bytes.len<=3 {
      def int a=int(bytes.get(1,0))
      def int b=int(bytes.get(2,0))
      def int format=status<240 ? 0x20000000 : 0x10000000
      return [[format|(status<<16)|(a<<8)|b]]
   }
   if status!=240 || bytes.len<2 || int(bytes[bytes.len-1])!=247 { return [] }
   def int end=bytes.len-1
   mut int at=1
   mut list packets=[]
   while at<end || packets.len==0 {
      def int count=min(6,end-at)
      def bool last=at+count==end
      def int phase=at==1 ? (last ? 0 : 1) : (last ? 3 : 2)
      mut int first=0x30000000|(phase<<20)|(count<<16)
      mut int second=0
      for i in range(count) {
         def int b=int(bytes[at+i])&127
         if i<2 { first=first|(b<<(8*(1-i))) }
         else { second=second|(b<<(8*(5-i))) }
      }
      packets=packets.append([first,second])
      at+=count
   }
   packets
}
