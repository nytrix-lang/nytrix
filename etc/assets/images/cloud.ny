#!/bin/ny
;; Regenerate clouds.png from its original seeded Perlin-Worley construction.
;; Recovered source: /tmp/scratch/anim/noise.py, authored 2026-12-21. Its saved
;; noise.png and the checked-in clouds.png have identical PNG and RGBA bytes.
;; This native port computes the same random lattices and volume; it contains
;; no baked image pixels and does not invoke Python, NumPy or another generator.
;;
;; The volume is 64 x 64 x 64, arranged as 8 x 8 tiles of 64 x 64 pixels.
;; Coordinates within each slice are (pixel - 0.5)/62 modulo one, preserving
;; the two wrap-border samples used by shaders/clouds.glsl::cloudCell.
;; Z samples are slice/64. Each channel is normalized over the whole volume:
;; R = 0.55*clamp(0.9*(Perlin4 + 0.5*Perlin8 + 0.25*Perlin16)+0.5)
;;     + 0.75*(0.6*Worley4 + 0.3*Worley8 + 0.1*Worley16)
;; G = 0.65*Worley8 + 0.35*Worley16
;; B = 0.65*Worley16 + 0.35*Worley28; A = Worley28.
;; Worley is clamp(1 - distance to the nearest periodic feature point).
;; Quantization truncates normalized values times 255, matching the original.
;;
;; The original generator used numpy.random.default_rng(7). Preserve its fixed
;; PCG XSL RR 128/64 initial state and 256-layer Gaussian draw order here;
;; substituting the standard library's different noise/RNG changes the asset.
;; PCG64 definition: https://numpy.org/doc/stable/reference/random/bit_generators/pcg64.html
;; Gaussian sampling reference: https://github.com/numpy/numpy/blob/v2.5.0/numpy/random/src/distributions/distributions.c
;; Layer bounds are derived at runtime from the fixed Gaussian tail and area;
;; no external tables or generated lattice files are required.
;;
;; Decoded RGBA SHA-256 (512 x 512, row-major):
;; 09c9137a741a3f97c8e16d38e2ac8eb6cfc8e29ebf7e5c5efa3c336345288523
;; Original PNG SHA-256:
;; 85e99fd73362850fd644933ba3b6b2c648010f8b73c129b0fddb47bcbebefa74
;; The native PNG encoder may produce different compressed bytes; decoded
;; RGBA equality is checked before writing. Load as linear RGBA8 with linear
;; filtering, repeat addressing and no mipmaps. Alpha is noise data, not opacity.
;;
;; From the repository root:
;;   ny --run=aot -O2 etc/assets/images/cloud.ny
;;   ny --run=aot -O2 etc/assets/images/cloud.ny --output /tmp/clouds.png
use core
use core.math (sqrt,exp,log,floor)
use core.math.hash (sha256_hex)
use core.math.parse.img as img
use core.os.args (argc,argv)

fn cloud_rng() ptr {
   ;; Eight little-endian 16-bit limbs keep every multiply/carry exact within
   ;; native integers. State, scratch, increment, multiplier, output follow.
   def ptr rng=zalloc(144)
   assert(rng,"cloud RNG allocation")
   def list state=[8248,27433,16730,39650,34961,59313,60612,40202]
   def list increment=[55641,49264,32602,26248,52927,52874,6294,50293]
   def list multiplier=[63045,40908,57188,17285,23972,8134,60677,9056]
   for i in range(8) {
      store32(rng,int(state[i]),i*4)
      store32(rng,int(increment[i]),64+i*4)
      store32(rng,int(multiplier[i]),96+i*4)
   }
   rng
}

fn cloud_word(ptr rng) {
   mut int carry=0
   for i in range(8) {
      mut int value=carry+load32(rng,64+i*4)
      for j in range(i+1) { value+=load32(rng,j*4)*load32(rng,96+(i-j)*4) }
      store32(rng,value&65535,32+i*4)
      carry=value>>16
   }
   memcpy(rng,ptr_add(rng,32),32)
   def int rotate=load32(rng,28)>>10,whole=rotate/16,bits=rotate%16
   for i in range(4) {
      def int a=(i+whole)%4,b=(a+1)%4
      def int low=load32(rng,a*4)^load32(rng,(a+4)*4)
      def int high=load32(rng,b*4)^load32(rng,(b+4)*4)
      store32(rng,((low>>bits)|(high<<(16-bits)))&65535,128+i*4)
   }
}

fn cloud_uniform(ptr rng) f64 {
   cloud_word(rng)
   def int value=(load32(rng,128)>>11)+(load32(rng,132)<<5)+(load32(rng,136)<<21)+(load32(rng,140)<<37)
   float(value)/9007199254740992.0
}

fn cloud_layers() ptr {
   def ptr layers=zalloc(256*24)
   assert(layers,"cloud Gaussian layer allocation")
   def f64 tail=3.654152885361009,area=0.004928673233974652,scale=4503599627370496.0
   mut f64 x=tail
   def f64 density=exp(-0.5*x*x)
   store64_f64(layers,float(floor(tail*density/area*scale)),0)
   store64_f64(layers,area/density/scale,2048)
   store64_f64(layers,1.0,4096)
   store64_f64(layers,tail/scale,2048+255*8)
   store64_f64(layers,density,4096+255*8)
   for i in range(254,0,-1) {
      def f64 previous=x
      x=sqrt(-2.0*log(area/previous+exp(-0.5*previous*previous)))
      store64_f64(layers,float(floor(x/previous*scale)),(i+1)*8)
      store64_f64(layers,x/scale,2048+i*8)
      store64_f64(layers,exp(-0.5*x*x),4096+i*8)
   }
   layers
}

fn cloud_normal(ptr rng,ptr layers) f64 {
   while true {
      cloud_word(rng)
      def int first=load32(rng,128),index=first&255
      def int magnitude=(first>>9)+(load32(rng,132)<<7)+(load32(rng,136)<<23)+((load32(rng,140)&8191)<<39)
      mut f64 value=float(magnitude)*float(load64_f64(layers,2048+index*8))
      if (first&256)!=0 { value= -value }
      if float(magnitude)<float(load64_f64(layers,index*8)) { return value }
      if index==0 {
         while true {
            def f64 x= -log(1.0-cloud_uniform(rng))/3.654152885361009
            def f64 y= -log(1.0-cloud_uniform(rng))
            if y+y>x*x { return (magnitude&256)!=0 ? -(3.654152885361009+x) : 3.654152885361009+x }
         }
      }
      def f64 top=float(load64_f64(layers,4096+(index-1)*8)),bottom=float(load64_f64(layers,4096+index*8))
      if (top-bottom)*cloud_uniform(rng)+bottom<exp(-0.5*value*value) { return value }
   }
   0.0
}

fn cloud_lattice(ptr rng,ptr layers,int frequency,bool gradient) ptr {
   def int count=frequency*frequency*frequency
   def ptr points=malloc(count*24)
   assert(points,"cloud lattice allocation")
   for i in range(count) {
      mut f64 x=gradient ? cloud_normal(rng,layers) : cloud_uniform(rng)
      mut f64 y=gradient ? cloud_normal(rng,layers) : cloud_uniform(rng)
      mut f64 z=gradient ? cloud_normal(rng,layers) : cloud_uniform(rng)
      if gradient {
         def f64 length=sqrt(x*x+y*y+z*z)
         x/=length y/=length z/=length
      }
      store64_f64(points,x,i*24) store64_f64(points,y,i*24+8) store64_f64(points,z,i*24+16)
   }
   points
}

fn cloud_fade(f64 t) f64 { t*t*t*(t*(t*6.0-15.0)+10.0) }

fn cloud_perlin(ptr points,int frequency,f64 x,f64 y,f64 z) f64 {
   def f64 qx=x*float(frequency),qy=y*float(frequency),qz=z*float(frequency)
   def int ix=floor(qx),iy=floor(qy),iz=floor(qz)
   def f64 fx=qx-float(ix),fy=qy-float(iy),fz=qz-float(iz)
   def f64 ux=cloud_fade(fx),uy=cloud_fade(fy),uz=cloud_fade(fz)
   mut f64 value=0.0
   for a in range(2) { for b in range(2) { for c in range(2) {
      def int at=(((ix+a)%frequency*frequency+(iy+b)%frequency)*frequency+(iz+c)%frequency)*24
      def f64 dot=float(load64_f64(points,at))*(fx-float(a))+float(load64_f64(points,at+8))*(fy-float(b))+float(load64_f64(points,at+16))*(fz-float(c))
      value+=dot*(a==1 ? ux : 1.0-ux)*(b==1 ? uy : 1.0-uy)*(c==1 ? uz : 1.0-uz)
   } } }
   value
}

fn cloud_worley(ptr points,int frequency,f64 x,f64 y,f64 z) f64 {
   def f64 qx=x*float(frequency),qy=y*float(frequency),qz=z*float(frequency)
   def int ix=floor(qx),iy=floor(qy),iz=floor(qz)
   def f64 fx=qx-float(ix),fy=qy-float(iy),fz=qz-float(iz)
   mut f64 nearest=9.0
   for a in range(-1,2) { for b in range(-1,2) { for c in range(-1,2) {
      def int at=(((ix+a+frequency)%frequency*frequency+(iy+b+frequency)%frequency)*frequency+(iz+c+frequency)%frequency)*24
      def f64 dx=float(a)+float(load64_f64(points,at))-fx
      def f64 dy=float(b)+float(load64_f64(points,at+8))-fy
      def f64 dz=float(c)+float(load64_f64(points,at+16))-fz
      def f64 distance=dx*dx+dy*dy+dz*dz
      if distance<nearest { nearest=distance }
   } } }
   def f64 value=1.0-sqrt(nearest)
   value<0.0 ? 0.0 : (value>1.0 ? 1.0 : value)
}

fn cloud_image() dict {
   def ptr rng=cloud_rng(),layers=cloud_layers()
   ;; Draw order is part of the asset: all three Gaussian lattices precede
   ;; the four uniform Worley lattices, in their original C-order layout.
   def ptr p4=cloud_lattice(rng,layers,4,true),p8=cloud_lattice(rng,layers,8,true),p16=cloud_lattice(rng,layers,16,true)
   def ptr w4=cloud_lattice(rng,layers,4,false),w8=cloud_lattice(rng,layers,8,false),w16=cloud_lattice(rng,layers,16,false),w28=cloud_lattice(rng,layers,28,false)
   free(rng) free(layers)
   def ptr volume=malloc(64*64*64*32)
   assert(volume,"cloud volume allocation")
   def list low=[1e30,1e30,1e30,1e30],high=[-1e30,-1e30,-1e30,-1e30]
   for slice in range(64) { for row in range(64) { for column in range(64) {
      def f64 sx=(float(column)-0.5)/62.0,sy=(float(row)-0.5)/62.0
      def f64 x=sx-float(floor(sx)),y=sy-float(floor(sy)),z=float(slice)/64.0
      mut f64 perlin=(cloud_perlin(p4,4,x,y,z)+cloud_perlin(p8,8,x,y,z)*0.5+cloud_perlin(p16,16,x,y,z)*0.25)*0.9+0.5
      if perlin<0.0 { perlin=0.0 }
      if perlin>1.0 { perlin=1.0 }
      def f64 a=cloud_worley(w4,4,x,y,z),b=cloud_worley(w8,8,x,y,z),c=cloud_worley(w16,16,x,y,z),d=cloud_worley(w28,28,x,y,z)
      def list channels=[perlin*0.55+(a*0.6+b*0.3+c*0.1)*0.75,b*0.65+c*0.35,c*0.65+d*0.35,d]
      def int at=((slice*64+row)*64+column)*32
      for channel in range(4) {
         def f64 value=float(channels[channel])
         store64_f64(volume,value,at+channel*8)
         if value<float(low[channel]) { low[channel]=value }
         if value>float(high[channel]) { high[channel]=value }
      }
   } } }
   free(p4) free(p8) free(p16) free(w4) free(w8) free(w16) free(w28)
   def str pixels=init_str(malloc(512*512*4+32),512*512*4)
   for slice in range(64) { for row in range(64) { for column in range(64) {
      def int source=((slice*64+row)*64+column)*32
      def int destination=((slice/8*64+row)*512+slice%8*64+column)*4
      for channel in range(4) {
         def f64 value=float(load64_f64(volume,source+channel*8))
         def int encoded=int((value-float(low[channel]))/(float(high[channel])-float(low[channel]))*255.0)
         store8(pixels,encoded<0 ? 0 : (encoded>255 ? 255 : encoded),destination+channel)
      }
   } } }
   free(volume)
   {"width":512,"height":512,"channels":4,"data":pixels}
}

fn regenerate() {
   assert(argc()==1 || (argc()==3 && argv(1)=="--output"),"Usage: cloud.ny [--output /path/to/clouds.png]")
   def image=cloud_image()
   def str pixels=image["data"]
   assert(sha256_hex(pixels)=="09c9137a741a3f97c8e16d38e2ac8eb6cfc8e29ebf7e5c5efa3c336345288523","Cloud generation differs from the original RGBA volume")
   def str destination=argc()==3 ? argv(2) : "etc/assets/images/clouds.png"
   assert(is_ok(img.save(image,destination,"png")),"Cannot write cloud volume: "+destination)
   print(destination+": 512x512 RGBA; original cloud volume hash matches")
}
regenerate()
