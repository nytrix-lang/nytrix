;; Static ground pages. The streaming thread lends a page to one worker
;; exclusively. Dynamic objects and the persistent edit log never enter it.
module core.os.render.viewer.graphics.voxel.bricks(peek,pack,restore,material,take,put,clear,stats,limit)
use core

;; 32x32 interior with a one cell stencil. The first 64 bytes hold byte
;; count, base, height, LRU links, key and offsets. A slab of four layers
;; has a 64-bit nonempty mask, followed by 64 brick descriptors. Each
;; descriptor has 64 occupancy bits and either a uniform palette index
;; or a byte offset to 4x4x4 palette indices. Zero is air.
def int COLS=55488
def int START=64+COLS
def int SLAB=8+64*12
def int PLANE=1156
def int BORDER=132

fn pack(ptr cells,ptr cols,int base,int ny) ptr {
   def int slabs=(ny+3)/4,edge=START+slabs*SLAB
   mut int end=edge+ny*BORDER
   def ptr p=malloc(end+slabs*4096)
   if !p { return 0 }
   store64(p,base,8) store64(p,ny,16) store64(p,edge,48)
   memcpy(p+64,cols,COLS)
   for y in range(ny) {
      def ptr src=cells+y*PLANE,dst=p+edge+y*BORDER
      memcpy(dst,src,34) memcpy(dst+34,src+1122,34)
      for z in range(32) {
         store8(dst,load8(src,34*z+34),68+2*z)
         store8(dst,load8(src,34*z+67),69+2*z)
      }
   }
   for s in range(slabs) {
      def ptr slab=p+START+s*SLAB
      memset(slab,0,8)
      for b in range(64) {
         def ptr brick=slab+8+b*12
         def int c=35+(b&7)*4+(b>>3)*136
         def int first=load8(cells,s*4*PLANE+c),word=first*16843009
         mut int changes=0,lo=0,hi=0
         for j in range(16) {
            def int y=s*4+(j>>2)
            def int row=y<ny ? load32(cells,y*PLANE+c+34*(j&3)) : 0
            store32(p,row,end+4*j)
            changes=changes|(row^word)
            ;; Four independent bytes. No carries cross lane boundaries.
            def int bits=(((row&0x7f7f7f7f)+0x7f7f7f7f)|row)&0x80808080
            def int mask=((bits>>7)&1)|((bits>>14)&2)|((bits>>21)&4)|((bits>>28)&8)
            if j<8 { lo=lo|mask<<(4*j) } else { hi=hi|mask<<(4*(j-8)) }
         }
         store32(brick,lo,0) store32(brick,hi,4)
         if (lo|hi)!=0 {
            def int i=b>>3
            store8(slab,load8(slab,i)|(1<<(b&7)),i)
         }
         store32(brick,changes==0 ? first : end,8)
         if changes!=0 { end+=64 }
      }
   }
   store64(p,end,0)
   def ptr page=malloc(end)
   if page { memcpy(page,p,end) }
   free(p)
   page
}

fn material(ptr page,int x,int y,int z) int {
   "Local x,z, absolute cell y. Query the unedited page."
   if !page || x<0 || z<0 || x>=32 || z>=32 { return 0 }
   def int k=y-load64(page,8)
   if k<0 || k>=load64(page,16) { return 0 }
   def ptr slab=page+START+(k>>2)*SLAB
   def int b=(z>>2)*8+(x>>2),i=(k&3)*16+(z&3)*4+(x&3)
   if (load8(slab,b>>3)&(1<<(b&7)))==0 { return 0 }
   def ptr brick=slab+8+12*b
   if (load8(brick,i>>3)&(1<<(i&7)))==0 { return 0 }
   def int code=load32(brick,8)
   code<256 ? code : load8(page,code+i)
}

fn restore(ptr page,ptr cells,ptr cols) {
   def int ny=load64(page,16),edge=load64(page,48)
   memcpy(cols,page+64,COLS)
   memset(cells,0,ny*PLANE)
   for y in range(ny) {
      def ptr dst=cells+y*PLANE,src=page+edge+y*BORDER
      memcpy(dst,src,34) memcpy(dst+1122,src+34,34)
      for z in range(32) {
         store8(dst,load8(src,68+2*z),34*z+34)
         store8(dst,load8(src,69+2*z),34*z+67)
      }
   }
   for s in range((ny+3)/4) {
      def ptr slab=page+START+s*SLAB
      for b in range(64) {
         if (load8(slab,b>>3)&(1<<(b&7)))==0 { continue }
         def int c=35+(b&7)*4+(b>>3)*136,code=load32(slab,16+12*b)
         for j in range(16) {
            def int y=s*4+(j>>2)
            if y>=ny { break }
            store32(cells,code<256 ? code*16843009 : load32(page,code+4*j),y*PLANE+c+34*(j&3))
         }
      }
   }
}

mut dict _pages={}
mut ptr _first=0
mut ptr _last=0
mut int _bytes=0
mut int _hits=0
mut int _miss=0
mut int _cap=67108864

fn _unlink(ptr p) {
   def ptr prev=load64(p,24),next=load64(p,32)
   if prev { store64(prev,next,32) } else { _first=next }
   if next { store64(next,prev,24) } else { _last=prev }
   _bytes-=load64(p,0)
   _pages.remove(load64(p,40))
}

fn limit(int bytes) {
   _cap=bytes>0 ? bytes : 0
   while _last && _bytes>_cap {
      def ptr old=_last
      _unlink(old)
      free(old)
   }
}

fn peek(int key) ptr { int(_pages.get(key,0)) }

fn take(int key) ptr {
   def ptr p=int(_pages.get(key,0))
   if p { _unlink(p) _hits+=1 } else { _miss+=1 }
   p
}

fn put(int key,ptr page) {
   if !page { return }
   def ptr old=int(_pages.get(key,0))
   if old { _unlink(old) free(old) }
   store64(page,0,24) store64(page,_first,32) store64(page,key,40)
   if _first { store64(_first,page,24) } else { _last=page }
   _first=page _pages[key]=page _bytes+=load64(page,0)
   limit(_cap)
}

fn clear() {
   def int cap=_cap
   limit(0)
   _pages={} _hits=0 _miss=0 _cap=cap
}

fn stats() list { [_bytes,_cap,_hits,_miss] }
