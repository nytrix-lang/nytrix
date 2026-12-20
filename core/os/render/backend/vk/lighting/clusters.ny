;; World-space Forward+ clusters. The fragment shader selects an
;; 8^3 cell using its interpolated world position and traverses its light mask.
;; Finite punctual lights are conservatively binned by their range sphere's
;; AABB; directional and range-less lights appear in the global mask.
;; The bounded UBO extension is below Vulkan's guaranteed 16 KiB limit.
module core.os.render.backend.vk.lighting.clusters(pack, build, bin_cpu, light_max, ubo_size, set_flags, flags)
use core
use core.mem
use core.math

fn light_max() int { 128 }

fn ubo_size() int { 14896 }

;; -1 restores environment defaults. Bits 0/1/2 select clusters, GPU binning
;; and candidate visualization respectively. Full evaluation is flag 0.
mut int _flags=-1

fn set_flags(int value) { _flags=value<0 ? -1 : (value&7) }

fn flags() int { _flags }

;; Preserve the legacy first eight lights and all existing scene fields.
def _HEADER=784
def _LO=800
def _HI=816
def _GLOBAL=832
def _EXTRA=848
def _CELLS=6608
def _GRID=8

fn _pos(int i) int { i<8 ? i*16 : _EXTRA+(i-8)*48 }

fn _col(int i) int { i<8 ? 128+i*16 : _EXTRA+(i-8)*48+16 }

fn _dir(int i) int { i<8 ? 256+i*16 : _EXTRA+(i-8)*48+32 }

fn pack(ptr dst, ptr src, int i, f64 exposure) {
   if !dst || !src || i<0 || i>=light_max() { return }
   def p=dst+_pos(i), c=dst+_col(i), d=dst+_dir(i)
   def intensity=load32_f32(src,24)
   for k in range(3) {
      store32_f32(p,load32_f32(src,4*k),4*k)
      store32_f32(c,load32_f32(src,12+4*k)*intensity*exposure,4*k)
      store32_f32(d,load32_f32(src,36+4*k),4*k)
   }
   store32_f32(p,float(load32(src,32)),12)
   store32_f32(c,load32_f32(src,28),12)
   store32_f32(d,load32_f32(src,48),12)
}

fn _set_bit(ptr p, int i) {
   def off=int(i/32)*4
   store32(p,load32(p,off)|(1<<(i%32)),off)
}

fn _cell(f64 x, f64 lo, f64 hi) int {
   int(max(0.0,min(7.0,(x-lo)/(hi-lo)*8.0)))
}

fn build(ptr dst, int count, bool clustered=true, bool bins=true) {
   ;; Caller zeroes the block before packing. <=8 uses the unchanged shader.
   if !dst || count<=8 { return }
   def int n=int(min(count,light_max()))
   store32(dst,n,_HEADER)
   store32(dst,clustered ? 1 : 2,_HEADER+4)
   mut bool active=false
   mut bool bounded=false
   mut f64 lx=0.0,ly=0.0,lz=0.0,hx=0.0,hy=0.0,hz=0.0
   for i in range(n) {
      def p=dst+_pos(i), c=dst+_col(i)
      def r=load32_f32(c,12)
      def cr=load32_f32(c,0),cg=load32_f32(c,4),cb=load32_f32(c,8)
      def energy=cr*cr+cg*cg+cb*cb
      if energy>=1.01e-8 { active=true }
      ;; Directional, infinite range and near-threshold colours are global.
      ;; The latter let GLSL decide the exact f32 active-light threshold.
      if energy<0.99e-8 { continue }
      if load32_f32(p,12)<0.5 || !(r>0.0) || energy<1.01e-8 {
         _set_bit(dst+_GLOBAL,i)
         continue
      }
      def x=load32_f32(p,0),y=load32_f32(p,4),z=load32_f32(p,8)
      if !(abs(x)<1e18 && abs(y)<1e18 && abs(z)<1e18 && r<1e18) {
         _set_bit(dst+_GLOBAL,i)
         continue
      }
      if !bounded {
         lx=x-r ly=y-r lz=z-r hx=x+r hy=y+r hz=z+r
         bounded=true
      } else {
         lx=min(lx,x-r) ly=min(ly,y-r) lz=min(lz,z-r)
         hx=max(hx,x+r) hy=max(hy,y+r) hz=max(hz,z+r)
      }
   }
   store32(dst,active ? 1 : 0,_HEADER+8)
   if !clustered || !bounded { return }
   ;; Expand each dimension before rounding to the shader's f32 bounds.
   def px=max(1e-5,max(abs(lx),abs(hx))*1e-5)
   def py=max(1e-5,max(abs(ly),abs(hy))*1e-5)
   def pz=max(1e-5,max(abs(lz),abs(hz))*1e-5)
   store32_f32(dst,lx-px,_LO) store32_f32(dst,hx+px,_HI)
   store32_f32(dst,ly-py,_LO+4) store32_f32(dst,hy+py,_HI+4)
   store32_f32(dst,lz-pz,_LO+8) store32_f32(dst,hz+pz,_HI+8)
   lx=load32_f32(dst,_LO) hx=load32_f32(dst,_HI)
   ly=load32_f32(dst,_LO+4) hy=load32_f32(dst,_HI+4)
   lz=load32_f32(dst,_LO+8) hz=load32_f32(dst,_HI+8)
   ;; Invalid or extreme grids use full evaluation instead of dropping lights.
   if !(hx>lx && hy>ly && hz>lz) || max(abs(lx),max(abs(ly),abs(lz)))>1e30 || max(abs(hx),max(abs(hy),abs(hz)))>1e30 {
      store32(dst,2,_HEADER+4)
      return
   }
   store32(dst,1,_HEADER+12)
   if bins { bin_cpu(dst) }
}

fn bin_cpu(ptr dst) {
   if !dst || load32(dst,_HEADER+4)!=1 || (load32(dst,_HEADER+12)&1)==0 { return }
   def int count=load32(dst,_HEADER)
   if count<=8 || count>light_max() { return }
   def lx=load32_f32(dst,_LO),hx=load32_f32(dst,_HI)
   def ly=load32_f32(dst,_LO+4),hy=load32_f32(dst,_HI+4)
   def lz=load32_f32(dst,_LO+8),hz=load32_f32(dst,_HI+8)
   memset(dst+_CELLS,0,512*16)
   for i in range(count) {
      def off=int(i/32)*4
      if (load32(dst+_GLOBAL,off)&(1<<(i%32)))!=0 { continue }
      def p=dst+_pos(i),c=dst+_col(i)
      def cr=load32_f32(c,0),cg=load32_f32(c,4),cb=load32_f32(c,8)
      if cr*cr+cg*cg+cb*cb<0.99e-8 { continue }
      def r=load32_f32(c,12)
      def x=load32_f32(p,0),y=load32_f32(p,4),z=load32_f32(p,8)
      ;; One cell of slack covers f32 boundary rounding conservatively.
      def int ax=int(max(0,_cell(x-r,lx,hx)-1)),bx=int(min(7,_cell(x+r,lx,hx)+1))
      def int ay=int(max(0,_cell(y-r,ly,hy)-1)),by=int(min(7,_cell(y+r,ly,hy)+1))
      def int az=int(max(0,_cell(z-r,lz,hz)-1)),bz=int(min(7,_cell(z+r,lz,hz)+1))
      mut int cz=az
      while cz<=bz {
         mut int cy=ay
         while cy<=by {
            mut int cx=ax
            while cx<=bx {
               _set_bit(dst+_CELLS+(cx+_GRID*(cy+_GRID*cz))*16,i)
               cx+=1
            }
            cy+=1
         }
         cz+=1
      }
   }
}
