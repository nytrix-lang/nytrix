;; Deterministic TLS handshake framing mutator; does not open sockets.
use core
use core.os
use core.math.random (seed,rand)
use core.os.net.tls13 (tls13_new_session,tls13_handshake_message,tls13_feed_bytes,tls13_zeroize)

fn dup_bytes(any src) bytes {
   def b=bytes(src.len)
   mut i=0
   while i<src.len {
      b=bytes_set(b,i,load8(src,i) & 255)
      i+=1
   }
   b
}

fn fuzz_target(any input) int {
   if !(is_bytes(input) || is_list(input) || is_str(input)) { return 0 }
   mut data=[]
   mut i=0
   while i<input.len {
      data=data.append(load8(input,i) & 255)
      i+=1
   }
   def msg=tls13_handshake_message(data)
   def s=tls13_new_session()
   _=tls13_feed_bytes(s,data)
   _=tls13_zeroize(s)
   if msg["ok"] && int(msg["type"]) > 255 { panic("handshake type out of range") }
   0
}

#main {
   def seed_msg=[2,0,0,0]
   mut base=bytes(4)
   mut i=0
   while i<4 {
      base=bytes_set(base,i,seed_msg[i])
      i+=1
   }
   seed(0x544c5331)
   mut runs=0
   fuzz_target(base)
   runs+=1
   def original=base
   mut iter=0
   while iter<10000 {
      mut m=dup_bytes(original)
      def mode=int(rand())%3
      if mode==0 && m.len>0 {
         def pos=int(rand())%m.len
         m=bytes_set(m,pos,(int(m.get(pos,0)) & 255) ^ (int(rand()) & 255))
      } elif mode==1 && m.len>0 {
         def n=int(rand())%m.len
         def cut=bytes(n)
         mut j=0
         while j<n {
            cut=bytes_set(cut,j,int(m.get(j,0)) & 255)
            j+=1
         }
         m=cut
      } elif m.len>0 {
         def pos2=int(rand())%m.len
         m=bytes_set(m,pos2,int(rand()) & 255)
      }
      fuzz_target(m)
      runs+=1
      iter+=1
   }
   print("fuzz_tls13 completed " + to_str(runs) + " executions")
}
