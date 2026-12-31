;; Sparse height deltas shared by the low-poly generator and the Vulkan
;; meadow passes. Each 32 m tile stores a 16x16 lattice of float offsets.
;; Lookups are in world space so leaving a tile does not discard its edits.
module core.os.render.viewer.graphics.geometry.relief(layer_at,sample,stamp,adjust,rows,replace_rows,revision,data,bytes,reset,available,enable)
use core
use core.math (floor)

def int SLOTS=256
def int HEADER=SLOTS*16

;; The three planes share a single tile index. Offsets match meadow.glsl.
def int PLANE=128*1024
def int bytes=HEADER+3*PLANE
mut ptr _table=0
mut int _count=0
mut int revision=0
mut bool available=false

fn enable(bool on) { available=on }

fn data() ptr { _table }

fn reset() {
   if _table { free(_table) _table=0 }
   _count=0 revision+=1
}

fn _address(int x,int z,bool create) int {
   def int a=x>>4,b=z>>4
   mut int s=(a*73+b*151)&255
   while true {
      def int slot=s*16
      mut int base=load32(_table,slot+8)
      if base==0 {
         if !create || _count>=128 { return 0 }
         base=HEADER+1024*_count
         _count+=1
         store32(_table,a,slot) store32(_table,b,slot+4) store32(_table,base,slot+8)
      }
      if load32(_table,slot)==(a&0xffffffff) && load32(_table,slot+4)==(b&0xffffffff) {
         return base+4*((x&15)+16*(z&15))
      }
      s=(s+1)&255
   }
   0
}

fn layer_at(int x,int z,int layer) f64 {
   if !_table || layer<0 || layer>2 { return 0.0 }
   def int k=_address(x,z,false)
   k==0 ? 0.0 : load32_f32(_table,k+layer*PLANE)
}

fn _at(int x,int z) f64 {
   def int k=_address(x,z,false)
   if !k { return 0.0 }
   def f64 h=load32_f32(_table,k)+load32_f32(_table,k+PLANE)
   h< -8.0 ? -8.0 : (h>8.0 ? 8.0 : h)
}

fn sample(f64 x,f64 z) f64 {
   if !_table { return 0.0 }
   def f64 u=x*0.5,v=(z+1.0)*0.5
   def int a=int(floor(u)),b=int(floor(v))
   def f64 f=u-float(a),g=v-float(b)
   if f+g<=1.0 {
      def f64 y=_at(a,b)
      return y+f*(_at(a+1,b)-y)+g*(_at(a,b+1)-y)
   }
   def f64 y=_at(a+1,b+1)
   y+(1.0-f)*(_at(a,b+1)-y)+(1.0-g)*(_at(a+1,b)-y)
}

fn adjust(list changes,int layer=0) bool {
   "Commit a brush footprint after all neighbouring heights have been sampled."
   if layer<0 || layer>2 || changes.len==0 || changes.len>450 { return false }
   if !_table { _table=zalloc(bytes) }
   if !_table { return false }
   ;; Count missing tiles before allocating. A refused mirrored stroke
   ;; must leave capacity for an ordinary stroke on either side.
   mut dict pending={}
   for row in changes {
      if row.len!=3 || abs(int(row[0]))>250010 || abs(int(row[1]))>250010 || !(abs(float(row[2]))<=16.0) { return false }
      def int x=int(row[0]),z=int(row[1])
      if abs(float(row[2]))>0.00001 && !_address(x,z,false) {
         pending[(x>>4)*65536+(z>>4)]=true
         if _count+pending.len>128 { return false }
      }
   }
   mut bool changed=false
   for row in changes {
      if abs(float(row[2]))<=0.00001 { continue }
      def int k=_address(int(row[0]),int(row[1]),true)
      if !k { return false }
      def int at=k+layer*PLANE
      def f64 old=load32_f32(_table,at),h=old+float(row[2]),limit=layer==2 ? 1.0 : 8.0
      def f64 value=h< -limit ? -limit : (h>limit ? limit : h)
      if abs(old-value)>0.00001 { store32_f32(_table,value,at) changed=true }
   }
   if changed { revision+=1 }
   changed
}

fn stamp(f64 x,f64 z,f64 radius,f64 amount) bool {
   "Positive lifts, negative cuts, zero restores. Clamp displacement to eight metres."
   if !(radius>=2.0 && radius<=12.0 && abs(x)<500000.0 && abs(z)<500000.0 && abs(amount)<=1.0) { return false }
   if !_table {
      if amount==0.0 { return false }
      _table=zalloc(bytes)
      if !_table { return false }
   }
   def int a=int(floor(x*0.5)),b=int(floor((z+1.0)*0.5)),r=int(radius*0.5)+1
   mut bool changed=false
   for j in range(b-r,b+r+1) { for i in range(a-r,a+r+1) {
         def f64 dx=float(i*2)-x,dz=float(j*2-1)-z
         def f64 t=1.0-(dx*dx+dz*dz)/(radius*radius)
         if t<=0.0 { continue }
         def int k=_address(i,j,amount!=0.0)
         if k==0 { continue }
         def f64 old=load32_f32(_table,k)
         def f64 h=amount==0.0 ? 0.0 : old+amount*t*t
         def f64 value=h< -8.0 ? -8.0 : (h>8.0 ? 8.0 : h)
         if old!=value { store32_f32(_table,value,k) changed=true }
      } }
   if changed { revision+=1 }
   changed
}

;; The persistent format stores lattice coordinates and IEEE-754 height
;; bits. Never deserialize pointers, hash slots or offsets from disk.
fn rows() list {
   mut list result=[]
   if !_table { return result }
   for i in range(SLOTS) {
      def int slot=i*16,base=load32(_table,slot+8)
      if base==0 { continue }
      def int a=load32(_table,slot),b=load32(_table,slot+4)
      def int x=(a>2147483647 ? a-4294967296 : a)*16
      def int z=(b>2147483647 ? b-4294967296 : b)*16
      for j in range(256) {
         def int bits=load32(_table,base+4*j)
         def int detail=load32(_table,base+4*j+PLANE),grass=load32(_table,base+4*j+2*PLANE)
         if detail!=0 || grass!=0 { result=result.append([x+(j&15),z+(j>>4),bits,detail,grass]) }
         elif bits!=0 { result=result.append([x+(j&15),z+(j>>4),bits]) }
      }
   }
   result
}

fn replace_rows(list samples) bool {
   "Build a replacement off to the side. Reject duplicate or invalid samples."
   if samples.len>32768 { return false }
   def ptr previous=_table
   def int count=_count
   def ptr fresh=zalloc(bytes)
   if !fresh { return false }
   _table=fresh _count=0
   mut int valid=0
   for row in samples {
      if !is_list(row) || (row.len!=3 && row.len!=5) || !is_int(row[0]) || !is_int(row[1]) { break }
      def int x=int(row[0]),z=int(row[1])
      if x< -250010 || x>250010 || z< -250010 || z>250010 { break }
      def int k=_address(x,z,true)
      if !k || load32(_table,k)!=0 || load32(_table,k+PLANE)!=0 || load32(_table,k+2*PLANE)!=0 { break }
      mut bool nonzero=false,good=true
      for i in range(row.len-2) {
         if !is_int(row[i+2]) || row[i+2]<0 || row[i+2]>4294967295 { good=false break }
         def int at=k+i*PLANE
         store32(_table,int(row[i+2]),at)
         def f64 value=load32_f32(_table,at)
         if !(abs(value)<=(i==2 ? 1.0 : 8.0)) { good=false break }
         if value!=0.0 { nonzero=true }
      }
      if !good || !nonzero { break }
      valid+=1
   }
   if valid!=samples.len {
      _table=previous _count=count free(fresh)
      return false
   }
   if previous { free(previous) }
   revision+=1
   true
}
