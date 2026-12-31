;; Personal-best runs reconstructed from a peer's timestamped poses.
;; Samples are keyed by vehicle ticks, independent of packet arrival time.
module core.math.physics.rival(create,release,observe,sample,best,cancel)
use core
use core.math.physics.bvh (read_f,write_f,low,high)

;; Header: course, sector, ticks, prior advertised best, count, bank,
;; replay count and duration. Two banks for ten minutes each at 20 Hz.
def int COUNT=12000
def int BANK=60000

fn create() ptr {
   def ptr p=malloc((8+2*BANK)*8)
   if p { memset(p,0,64) write_f(p,0,-1.0) }
   p
}

fn release(ptr p) { if p { free(p) } }

fn best(ptr p) int { p ? int(read_f(p,7)) : 0 }

fn cancel(ptr p) {
   if p { write_f(p,1,0.0) write_f(p,2,0.0) write_f(p,4,0.0) }
}

fn observe(ptr p,int track,int sector,int ticks,int record,list pose) {
   if !p { return }
   if track!=int(read_f(p,0)) { memset(p,0,64) write_f(p,0,float(track)) }
   if sector<1 || sector>12 || ticks<0 || pose.len!=4 { cancel(p) return }
   def int old=int(read_f(p,1)),last=int(read_f(p,2)),prev=int(read_f(p,3))
   if sector==1 && old==12 && ticks<120 && record>=last && record-last<=120 &&
   (prev==0 || record<prev) && (best(p)==0 || best(p)>record) && read_f(p,4)>=12.0 {
      write_f(p,6,read_f(p,4)) write_f(p,7,float(record))
      write_f(p,5,1.0-read_f(p,5))
   }
   if ticks<last || ticks-last>120 || sector<old || sector>old+1 { cancel(p) }
   write_f(p,3,float(record))
   def int count=int(read_f(p,4))
   if count==0 && (sector!=1 || ticks>120) { return }
   if count>=COUNT { cancel(p) return }
   write_f(p,1,float(sector)) write_f(p,2,float(ticks))
   def int a=8+int(read_f(p,5))*BANK+count*5
   if count>0 && ticks-int(read_f(p,a-5))<10 { return }
   write_f(p,a,float(ticks))
   mut int k=0
   while k<4 { write_f(p,a+1+k,float(pose[k])) k+=1 }
   write_f(p,4,float(count+1))
}

fn sample(ptr p,int track,int ticks,list out) bool {
   if !p || out.len!=4 || ticks<0 || ticks>=best(p) || int(read_f(p,0))!=track { return false }
   def int start=8+(1-int(read_f(p,5)))*BANK
   mut int i=0,j=int(read_f(p,6))-1
   while i+1<j {
      def int mid=(i+j)/2
      if read_f(p,start+5*mid)<=float(ticks) { i=mid } else { j=mid }
   }
   def int a=start+i*5,b=start+j*5
   def f64 t=low(1.0,high(0.0,(float(ticks)-read_f(p,a))/(read_f(p,b)-read_f(p,a))))
   mut int k=1
   while k<=4 {
      mut f64 d=read_f(p,b+k)-read_f(p,a+k)
      if k==4 {
         while d>180.0 { d-=360.0 }
         while d< -180.0 { d+=360.0 }
      }
      out[k-1]=read_f(p,a+k)+d*t
      k+=1
   }
   true
}
