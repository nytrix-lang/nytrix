;; Keywords: platform window gamepad dualsense ps5 adaptive trigger haptics hid
;; DualSense adaptive trigger reports, shared by every OS backend.
;; A trigger effect is 11 bytes: a mode and ten parameters. The trigger
;; keeps its effect until the next report that names it, so callers send
;; only on change. Encodings follow the public DualSense output report
;; layout (hid-playstation in Linux); zones are the trigger travel split
;; into ten steps, 0 at rest and 9 fully pulled.
;; References:
;; - core.os.render.window.platform.linux.joystick
module core.os.render.window.platform.dualsense(OFF,FEEDBACK,WEAPON,VIBRATION,effect,usb_report,bt_report,crc32,is_dualsense)
use core

def OFF=0x05
def FEEDBACK=0x21
def WEAPON=0x25
def VIBRATION=0x26
def USB_SIZE=63
def BT_SIZE=78

fn _clamp(int v,int lo,int hi) int { v<lo ? lo : (v>hi ? hi : v) }

fn _zones(int mode,int position,int level) list {
   ;; Ten 3-bit levels from `position` to the end of travel.
   mut int active=0
   mut int packed=0
   def int value=(level-1)&7
   mut int i=_clamp(position,0,9)
   while i<10 {
      active=active|(1<<i)
      packed=packed|(value<<(3*i))
      i+=1
   }
   [mode,active&0xff,(active>>8)&0xff,packed&0xff,(packed>>8)&0xff,(packed>>16)&0xff,(packed>>24)&0xff,0,0,0,0]
}

fn effect(int mode,int a=0,int b=0,int c=0) list {
   "Eleven effect bytes. FEEDBACK(position 0-9, strength 1-8): resistance from a point on. WEAPON(start 2-7, end start+1..8, strength 1-8): a wall that breaks like a trigger sear. VIBRATION(position 0-9, amplitude 1-8, frequency Hz): a buzz past a point. Anything else, or a strength of 0, releases the trigger."
   if mode==FEEDBACK && b>0 { return _zones(FEEDBACK,a,_clamp(b,1,8)) }
   if mode==WEAPON && c>0 {
      def int start=_clamp(a,2,7)
      def int end=_clamp(b,start+1,8)
      def int zones=(1<<start)|(1<<end)
      return [WEAPON,zones&0xff,(zones>>8)&0xff,_clamp(c,1,8)-1,0,0,0,0,0,0,0]
   }
   if mode==VIBRATION && b>0 {
      mut z=_zones(VIBRATION,a,_clamp(b,1,8))
      z[9]=_clamp(c,1,255)
      return z
   }
   [OFF,0,0,0,0,0,0,0,0,0,0]
}

;; valid_flag0: 0x04 right trigger, 0x08 left trigger, 0x01|0x02 rumble
;; (compatible vibration through the haptics select). Nothing else is
;; flagged, so lights and audio set by the system stay as they are.
;; rumble is [strong, weak] in 0..1, or 0 to leave the motors alone.
fn _byte01(any v) int {
   def f64 x=float(v)
   if x<=0.0 { return 0 }
   if x>=1.0 { return 255 }
   int(x*255.0)
}

fn _common(list right,list left,any rumble=0) list {
   mut out=[]
   mut int i=0
   while i<47 { out=append(out,0) i+=1 }
   mut int flags=0
   if right.len==11 { flags=flags|0x04 }
   if left.len==11 { flags=flags|0x08 }
   if is_list(rumble) && rumble.len==2 {
      flags=flags|0x03
      ;; motor_right is the small high-frequency one, motor_left the heavy.
      out[2]=_byte01(rumble[1])
      out[3]=_byte01(rumble[0])
   }
   out[0]=flags
   i=0
   while i<11 {
      if right.len==11 { out[10+i]=int(right[i])&0xff }
      if left.len==11 { out[21+i]=int(left[i])&0xff }
      i+=1
   }
   out
}

fn usb_report(list right,list left,any rumble=0) list {
   "Output report 0x02 for a wired DualSense; pass [] for a trigger to leave unchanged, and [strong, weak] (0..1) as rumble to drive the motors."
   mut out=[0x02]
   for v in _common(right,left,rumble) { out=append(out,v) }
   while out.len<USB_SIZE { out=append(out,0) }
   out
}

fn crc32(list bytes,int seed_byte) int {
   "CRC-32 (zlib polynomial) of one seed byte followed by the bytes."
   mut int crc=0xffffffff
   mut int i= -1
   while i<bytes.len {
      def int v=i<0 ? seed_byte : int(bytes[i])
      crc=crc^(v&0xff)
      mut int k=0
      while k<8 {
         crc=(crc&1)==1 ? ((crc>>1)^0xedb88320) : (crc>>1)
         k+=1
      }
      i+=1
   }
   (crc^0xffffffff)&0xffffffff
}

fn bt_report(int seq,list right,list left,any rumble=0) list {
   "Output report 0x31 for a DualSense over Bluetooth, with its CRC; rumble as in usb_report."
   mut out=[0x31,(seq&15)<<4,0x10]
   for v in _common(right,left,rumble) { out=append(out,v) }
   while out.len<BT_SIZE-4 { out=append(out,0) }
   def int crc=crc32(out,0xa2)
   out=append(out,crc&0xff)
   out=append(out,(crc>>8)&0xff)
   out=append(out,(crc>>16)&0xff)
   out=append(out,(crc>>24)&0xff)
   out
}

fn is_dualsense(int vendor,int product) bool {
   "Sony DualSense or DualSense Edge."
   vendor==0x054c && (product==0x0ce6 || product==0x0df2)
}

#main {
   assert(crc32([0x32,0x33,0x34,0x35,0x36,0x37,0x38,0x39],0x31)==0xcbf43926, "crc32 check value")
   def w=effect(WEAPON,2,5,8)
   assert(w[0]==0x25 && w[1]==0x24 && w[2]==0 && w[3]==7, "weapon zones")
   def f=effect(FEEDBACK,8,1)
   assert(f[1]==0x00 && f[2]==0x03 && f[3]==0, "feedback zones")
   assert(usb_report(w,[]).len==63 && usb_report(w,[])[1]==0x04 && usb_report(w,[])[11]==0x25, "usb layout")
   def r=bt_report(1,[],effect(OFF))
   assert(r.len==78 && r[1]==0x10 && r[3]==0x08 && r[24]==0x05, "bt layout")
   def u=usb_report([],[],[1.0,0.5])
   assert(u[1]==0x03 && u[3]==127 && u[4]==255 && u[11]==0, "usb rumble bytes")
   def b=bt_report(2,[],[],[0.0,1.0])
   assert(b[3]==0x03 && b[5]==255 && b[6]==0, "bt rumble bytes")
   print("✓ core.os.render.window.platform.dualsense self-test passed")
}
