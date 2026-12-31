;; The trees of the block world. Each one is modelled once, in half-metre
;; blocks, when the world opens. Near chunks stamp those blocks into their
;; grid; far chunks draw the merged faces of the same model at one, two and
;; four metres. Height, outline and colour therefore agree at every
;; distance. Workers only read the finished models.
module core.os.render.viewer.graphics.voxel.trees(open,close,pick,top,low,high,code,faces,face_count,net,net_count,WIDE,TALL,MARGIN,SPRUCE,OAK,ACACIA,POPLAR,CACTUS,BUSH)
use core
use core.math (sin,cos,sqrt,floor,abs)

def int WIDE=40 ; half-metre cells across a model
def int TALL=52
def f64 MARGIN=10.0 ; metres a crown may reach from its trunk
def int CELLS=83200 ; WIDE*TALL*WIDE
def int SPRUCE=0
def int OAK=1
def int ACACIA=2
def int POPLAR=3
def int CACTUS=4
def int BUSH=5
def int KINDS=6
def int SIZES=10 ; models of a kind, small to giant
def int MODELS=60
def int LOTS=9000 ; faces one model may take while it is built

;; Cells hold 1 for bark, 2 for leaves, 3 for the leaves open to the sky.
mut ptr _cells=0 ; three sizes a model: 0.5, 1 and 2 m cells
mut ptr _heads=0 ; [low y, high y, faces and count of three sizes]
def int STRIDE=95160 ; CELLS + CELLS/8 + CELLS/64 + spare
def int HEAD=80
mut ptr _nets=0 ; [corners, faces] of bark, crown and coarse crown a model
def int NET=32 ; a corner: x y z, normal, spare

fn net(int model,int part) ptr { load64(_nets,48*model+16*part) }

fn net_count(int model,int part) int { load64(_nets,48*model+16*part+8) }

fn _at(int model,int mip) ptr { _cells+STRIDE*model+(mip==0 ? 0 : (mip==1 ? 83200 : 93600)) }

fn low(int model) int { load64(_heads,HEAD*model) }

fn high(int model) int { load64(_heads,HEAD*model+8) }

fn top(int model) f64 { 0.5*float(load64(_heads,HEAD*model+8)+1) }

fn code(int model,int mip) ptr { _at(model,mip) }

fn faces(int model,int size) ptr { load64(_heads,HEAD*model+16+16*size) }

fn face_count(int model,int size) int { load64(_heads,HEAD*model+24+16*size) }

fn _hash(int a,int b,int c) f64 {
   mut int h=((a&0xffff)*0x27d4eb2d+(b&0xffff)*0x165667b1+(c&0xffff)*0x9e3779b9)&0xffffffff
   h=h^(h>>15)
   h=(h*0x5ebca6b)&0xffffffff
   h=h^(h>>13)
   h=(h*0x42b2ae35)&0xffffffff
   float((h^(h>>16))&65535)/65536.0
}

fn _set(ptr grid,int x,int y,int z,int kind) {
   if x<1 || y<0 || z<1 || x>=WIDE-1 || y>=TALL-1 || z>=WIDE-1 { return }
   def int i=(y*WIDE+z)*WIDE+x
   if kind==1 || load8(grid,i)==0 { store8(grid,kind,i) }
}

fn _blob(ptr grid,int seed,f64 cx,f64 cy,f64 cz,f64 rx,f64 ry,f64 ragged) {
   ;; A tuft of leaves in cells, its rim broken into clumps of two.
   mut int y=int(cy-ry)-1
   while f64(y)<=cy+ry+1.0 {
      mut int z=int(cz-rx)-1
      while f64(z)<=cz+rx+1.0 {
         mut int x=int(cx-rx)-1
         while f64(x)<=cx+rx+1.0 {
            def f64 dx=(float(x)+0.5-cx)/rx,dy=(float(y)+0.5-cy)/ry,dz=(float(z)+0.5-cz)/rx
            def f64 d=dx*dx+dy*dy+dz*dz
            if d<1.0-ragged { _set(grid,x,y,z,2) }
            elif d<1.0 {
               def f64 rough=0.62*_hash((x+64)>>1,(z+64)>>1,seed+((y+64)>>1)*31)+0.38*_hash(x+64,z+64,seed+7+(y+64)*17)
               if d<1.0-ragged*rough { _set(grid,x,y,z,2) }
            }
            x+=1
         }
         z+=1
      }
      y+=1
   }
}

fn _limb(ptr grid,f64 ax,f64 ay,f64 az,f64 bx,f64 by,f64 bz,int thick) {
   ;; Bark from one point to another, `thick` cells wide.
   def f64 dx=bx-ax,dy=by-ay,dz=bz-az
   def int n=int(1.6*sqrt(dx*dx+dy*dy+dz*dz))+1
   mut int k=0
   while k<=n {
      def f64 t=float(k)/float(n)
      def int x=int(ax+dx*t),y=int(ay+dy*t),z=int(az+dz*t)
      mut int i=0
      while i<thick { mut int j=0 while j<thick { _set(grid,x+i,y,z+j,1) j+=1 } i+=1 }
      k+=1
   }
}

fn _spruce(ptr grid,int seed,f64 tall) {
   ;; Tiers of boughs, wide at the hem and drawn in above it.
   def int h=int(tall*2.0)
   def f64 wide=(1.15+0.165*tall)*2.0*(0.88+0.24*_hash(seed,1,1)),bare=0.10+0.07*_hash(seed,2,1)
   def int big=tall>15.0 ? 1 : 0
   mut int y=0
   while y<h-3 {
      _set(grid,20,y,20,1)
      if tall>6.0 && y<int(float(h)*0.72) { _set(grid,21,y,20,1) _set(grid,20,y,21,1) _set(grid,21,y,21,1) }
      if big==1 && y<h/4 { for i in range(4) { _set(grid,19,y,19+i,1) _set(grid,22,y,19+i,1) _set(grid,19+i,y,19,1) _set(grid,19+i,y,22,1) } }
      y+=1
   }
   def f64 first=bare*float(h)
   def int tiers=int(tall*0.62)+2
   y=int(first)
   while y<h {
      def f64 k=(float(y)-first)/(float(h)-first),run=float(tiers)*(1.0-(1.0-k)*(1.0-0.30*k))
      def int tier=int(run)
      def f64 saw=run-float(tier),step=float(tier)/float(tiers)
      ;; The hem of a tier follows the cone, its shoulder pulls in.
      def f64 cone=wide*(1.0-step*0.94)*(1.0-0.52*saw)+0.6
      def int lobes=5+(tier&1)
      def f64 turn=2.4*float(tier)+float(seed&15)
      def int r=int(cone)+3
      mut int dz= -r
      while dz<=r+1 {
         mut int dx= -r
         while dx<=r+1 {
            def f64 u=float(dx)-0.5,v=float(dz)-0.5,d=sqrt(u*u+v*v)
            ;; Boughs: the rim runs in and out like the arms of a star.
            def f64 cu=d>0.1 ? u/d : 1.0,sv=d>0.1 ? v/d : 0.0
            def f64 a=cu*cos(turn)+sv*sin(turn),b=2.0*a*a-1.0
            def f64 star=lobes==5 ? 16.0*a*a*a*a*a-20.0*a*a*a+5.0*a : 4.0*b*b*b-3.0*b
            def f64 rim=cone*(0.90+0.15*star)-0.9*_hash(dx+64,dz+64,seed+tier)
            if d<rim || (d<0.8 && y<h-1) || (y>=h-3 && dx==0 && dz==0) { _set(grid,20+dx,y,20+dz,2) }
            dx+=1
         }
         dz+=1
      }
      y+=1
   }
}

fn _oak(ptr grid,int seed,f64 tall) {
   ;; A trunk that forks into limbs, each under its own dome of leaves.
   def f64 h=tall*2.0,fork=h*(0.34+0.08*_hash(seed,3,1))
   def int thick=tall>12.5 ? 4 : (tall>5.5 ? 2 : 1),off=thick==4 ? 19 : 20
   def f64 lean=2.0*(_hash(seed,4,1)-0.5),sway=2.0*(_hash(seed,5,1)-0.5)
   _limb(grid,float(off),0.0,float(off),float(off)+lean,fork,float(off)+sway,thick)
   if thick>1 {
      ;; Roots spread at the foot.
      for i in range(4) {
         def int x=off+(i==0 ? -1 : (i==1 ? thick : (i&1))),z=off+(i==2 ? -1 : (i==3 ? thick : (i&1)))
         _set(grid,x,0,z,1) if thick>2 { _set(grid,x,1,z,1) }
      }
   }
   def f64 x0=20.5+lean,z0=20.5+sway
   _limb(grid,x0,fork,z0,x0,h*0.74,z0,thick>2 ? 2 : 1)
   ;; One family of trees with both high, narrow leaders and broad
   ;; spreading crowns. The reduced meshes inherit the same silhouette.
   def f64 spread=_hash(seed,14,39),bend=_hash(seed,7,23)-0.5
   _blob(grid,seed,x0+h*0.09*bend,h*0.76,z0,h*(0.175+0.094*spread)+0.8,h*(0.235-0.052*spread)+0.6,0.39)
   def int arms=tall>6.0 ? (tall>11.0 ? 7 : 5) : 3
   for i in range(arms) {
      def f64 a=2.399963*float(i)+6.2831853*_hash(seed,2,6)+0.85*_hash(seed,i,6)
      def f64 out_=h*(0.145+0.115*spread+0.085*_hash(seed,i,7))
      def f64 up=h*(0.46+0.235*_hash(seed,i,8)),r=h*(0.124+0.059*_hash(seed,i,9))+0.87
      def f64 reach=out_+r>18.0 ? 18.0-r : out_
      def f64 x=x0+reach*cos(a),z=z0+reach*sin(a)
      def f64 joint=fork*(0.86+0.14*_hash(seed,i,10))
      def f64 elbow=joint+0.27*(up-joint),ex=x0+0.68*(x-x0),ez=z0+0.68*(z-z0)
      _limb(grid,x0,joint,z0,ex,elbow,ez,1)
      _limb(grid,ex,elbow,ez,x,up,z,1)
      _blob(grid,seed+i*13,x,up+0.25*r,z,r,r*(0.60+0.21*_hash(seed,i,30)),0.41)
      if tall>5.0 && i%2==0 {
         _blob(grid,seed+21*i,x+0.67*r*cos(a+1.24),up+0.72*r,z+0.67*r*sin(a+1.24),r*0.62,r*0.50,0.29)
      }
   }
}

fn _acacia(ptr grid,int seed,f64 tall) {
   ;; A leaning stem that carries flat sheets of leaves.
   def f64 h=tall*2.0,a=6.2831853*_hash(seed,1,2),lean=h*0.16
   def f64 mx=20.0+lean*cos(a),mz=20.0+lean*sin(a)
   _limb(grid,20.0,0.0,20.0,20.0,h*0.30,20.0,2)
   _limb(grid,20.0,h*0.30,20.0,mx,h*0.62,mz,2)
   for i in range(3) {
      def f64 b=a+2.0943951*float(i)+0.8*_hash(seed,i,3),run=h*(i==0 ? 0.10 : 0.22)
      def f64 x=mx+run*cos(b),z=mz+run*sin(b),y=h*(0.94-0.11*float(i)),r=h*(0.27-0.04*float(i))+1.0
      _limb(grid,mx,h*0.60,mz,x,y-1.0,z,1)
      _blob(grid,seed+i*5,x,y,z,r,1.9,0.34)
   }
}

fn _poplar(ptr grid,int seed,f64 tall) {
   ;; A slim flame of leaves on a clean stem.
   def f64 h=tall*2.0
   _limb(grid,20.0,0.0,20.0,20.0,h*0.80,20.0,tall>7.0 ? 2 : 1)
   for i in range(6) {
      def f64 k=float(i)/5.0,a=2.4*float(i)+float(seed&7),bulge=1.0-(k-0.36)*(k-0.36)*1.9
      def f64 r=(1.6+0.115*h)*bulge,off=0.32*r
      _blob(grid,seed+i*3,20.5+off*cos(a),h*(0.27+0.62*k),20.5+off*sin(a),r,h*0.125+0.8,0.40)
   }
}

fn _cactus(ptr grid,int seed,f64 tall) {
   def int h=int(tall*2.0)
   for y in range(h) { for i in range(4) { _set(grid,20+(i&1),y,20+(i>>1),2) } }
   def int arms=1+(seed&1)
   for i in range(arms+1) {
      def int side=i==0 ? 1 : -1,from=h/3+int(3.0*_hash(seed,i,2)),up=from+3+int(4.0*_hash(seed,i,3))
      if i>arms { break }
      def bool along=((seed>>1)&1)==1
      for k in range(3) {
         def int q=side>0 ? 22+k : 19-k
         for w in range(2) { _set(grid,along ? q : 20+w,from,along ? 20+w : q,2) }
      }
      mut int y=from
      while y<up {
         def int q=side>0 ? 24 : 17
         for w in range(2) { _set(grid,along ? q : 20+w,y,along ? 20+w : q,2) }
         y+=1
      }
   }
}

fn _bush(ptr grid,int seed,f64 tall) {
   def f64 r=tall*1.5+0.8
   _blob(grid,seed,20.5,r*0.45,20.5,r,r*0.85,0.40)
   _blob(grid,seed+3,20.5+r*0.7*cos(float(seed)),r*0.25,20.5+r*0.7*sin(float(seed)),r*0.7,r*0.62,0.40)
}

fn _shrink(ptr from,ptr to,int by) {
   ;; Cells of `by` half metres. The share of a cell that must be filled is
   ;; chosen for each model so that its bulk stays the same: a crown neither
   ;; thins nor swells when a chunk changes its level of detail.
   def int w=WIDE/by,t=TALL/by,room=by*by*by,n=w*w*t
   def ptr count=zalloc(8*n),seen=zalloc(8*(room+2))
   if !count || !seen { free(count) free(seen) return }
   mut int volume=0
   for y in range(t*by) { for z in range(WIDE) { for x in range(WIDE) {
            def int c=load8(from,(y*WIDE+z)*WIDE+x)
            if c==0 { continue }
            def int at=8*(((y/by)*w+z/by)*w+x/by)+(c==1 ? 4 : 0)
            store32(count,load32(count,at)+1,at) volume+=1
         } } }
   for i in range(n) { def int k=load32(count,8*i)+load32(count,8*i+4) store64(seen,load64(seen,8*k)+1,8*k) }
   mut int need=room,most=0,best=1<<30,k=room
   while k>0 {
      most+=load64(seen,8*k)*room
      def int off=abs(most-volume)
      if most>0 && off<best { best=off need=k }
      k-=1
   }
   for i in range(n) {
      def int leaf=load32(count,8*i),bark=load32(count,8*i+4)
      store8(to,leaf+bark>=need ? (bark>leaf ? 1 : 2) : 0,i)
   }
   free(count) free(seen)
}

fn _crest(ptr grid,int wide,int tall) {
   ;; Mark the leaves that see the sky: they may carry snow.
   for y in range(tall-1) { for i in range(wide*wide) {
         def int c=y*wide*wide+i
         if load8(grid,c)==2 && load8(grid,c+wide*wide)==0 { store8(grid,3,c) }
      } }
}

fn _full(ptr grid,int i) int { load8(grid,i)==0 ? 0 : 1 }

fn _mesh(ptr grid,int wide,int tall,f64 cell,ptr out) int {
   ;; Merged outside faces: [axis, side, code, dark, d, u0, v0, u1, v1].
   def ptr mask=malloc(4*wide*tall)
   if !mask { return 0 }
   def f64 mid=0.5*float(wide)
   mut int n=0
   for axis in range(3) {
      def int sd=axis==0 ? 1 : (axis==1 ? wide*wide : wide)
      def int su=axis==0 ? wide*wide : (axis==1 ? wide : 1),sv=axis==0 ? wide : (axis==1 ? 1 : wide*wide)
      def int nd=axis==1 ? tall : wide,nu=axis==0 ? tall : wide,nv=axis==2 ? tall : wide
      for side in range(2) {
         def int step=side==1 ? sd : -sd
         for d in range(nd) {
            mut int found=0
            for v in range(nv) { for u in range(nu) {
                  def int i=d*sd+u*su+v*sv,c=load8(grid,i)
                  mut int key=0
                  if c>0 && (d+(side==1 ? 1 : -1)<0 || d+(side==1 ? 1 : -1)>=nd || load8(grid,i+step)==0) && !(axis==1 && side==0 && d==0) {
                     ;; How much of the ring in front of the face is leaves
                     ;; stands in for the corner shading of near blocks.
                     mut int ring=0
                     if d+(side==1 ? 1 : -1)>=0 && d+(side==1 ? 1 : -1)<nd {
                        def int e=i+step
                        if u>0 { ring+=_full(grid,e-su) } if u<nu-1 { ring+=_full(grid,e+su) }
                        if v>0 { ring+=_full(grid,e-sv) } if v<nv-1 { ring+=_full(grid,e+sv) }
                     }
                     key=(c==3 && axis==1 && side==1 ? 3 : (c==1 ? 1 : 2))|((ring>1 ? 2 : ring)<<4)
                     found+=1
                  }
                  store32(mask,key,4*(u+nu*v))
               } }
            if found==0 { continue }
            for v in range(nv) {
               mut int u=0
               while u<nu {
                  def int key=load32(mask,4*(u+nu*v))
                  if key==0 { u+=1 continue }
                  mut int w=1,h=1
                  while u+w<nu && load32(mask,4*(u+w+nu*v))==key { w+=1 }
                  while v+h<nv {
                     mut int k=0
                     while k<w && load32(mask,4*(u+k+nu*(v+h)))==key { k+=1 }
                     if k<w { break }
                     h+=1
                  }
                  for j in range(h) { memset(mask+4*(u+nu*(v+j)),0,4*w) }
                  if n<LOTS {
                     def ptr q=out+36*n
                     ;; Across the trunk a face counts from the middle, upwards from the foot.
                     def f64 od=axis==1 ? 0.0 : mid,ou=axis==0 ? 0.0 : mid,ov=axis==2 ? 0.0 : mid
                     store32(q,axis,0) store32(q,side,4) store32(q,key&15,8) store32(q,key>>4,12)
                     store32_f32(q,(float(d+side)-od)*cell,16)
                     store32_f32(q,(float(u)-ou)*cell,20) store32_f32(q,(float(v)-ov)*cell,24)
                     store32_f32(q,(float(u+w)-ou)*cell,28) store32_f32(q,(float(v+h)-ov)*cell,32)
                     n+=1
                  }
                  u+=w
               }
            }
         }
      }
   }
   free(mask)
   n
}

fn _boxes(ptr grid,int kind,ptr out) int {
   ;; Seen from a kilometre away: one block a band, as wide as the crown is
   ;; there on average.
   mut int lo=TALL,hi=0
   for y in range(TALL) { for i in range(WIDE*WIDE) { if load8(grid,y*WIDE*WIDE+i)>1 { if y<lo { lo=y } if y>hi { hi=y } } } }
   if hi<=lo { return 0 }
   def int bands=kind==SPRUCE ? 3 : (kind==OAK || kind==POPLAR ? 2 : 1)
   mut int n=0
   for b in range(bands) {
      def int y0=lo+(hi+1-lo)*b/bands,y1=lo+(hi+1-lo)*(b+1)/bands
      mut int count=0
      mut f64 sx=0.0,sz=0.0
      mut int y=y0
      while y<y1 {
         for z in range(WIDE) { for x in range(WIDE) { if load8(grid,(y*WIDE+z)*WIDE+x)>1 { count+=1 sx+=float(x)+0.5 sz+=float(z)+0.5 } } }
         y+=1
      }
      if count==0 { continue }
      def f64 r=0.25*sqrt(float(count)/float(y1-y0))*1.04,cx=(sx/float(count)-20.0)*0.5,cz=(sz/float(count)-20.0)*0.5
      ;; The lowest band runs down to the ground and hides the bare stem.
      def f64 a=b==0 ? 0.5*float(y0)*0.55 : 0.5*float(y0),t=0.5*float(y1)
      for f in range(5) {
         def int axis=f<2 ? 0 : (f<4 ? 2 : 1),side=f==4 ? 1 : f&1
         def ptr q=out+36*n
         store32(q,axis,0) store32(q,side,4) store32(q,f==4 ? 3 : 2,8) store32(q,f==4 && b<bands-1 ? 1 : 0,12)
         store32_f32(q,axis==1 ? t : (axis==0 ? cx : cz)+(side==1 ? r : -r),16)
         ;; u and v run y,z on the x sides, z,x on top and x,y on the z sides.
         store32_f32(q,axis==0 ? a : (axis==1 ? cz-r : cx-r),20) store32_f32(q,axis==0 ? cz-r : (axis==1 ? cx-r : a),24)
         store32_f32(q,axis==0 ? t : (axis==1 ? cz+r : cx+r),28) store32_f32(q,axis==0 ? cz+r : (axis==1 ? cx+r : t),32)
         n+=1
      }
   }
   n
}

fn _soften(ptr f,ptr tmp,int n,int stride) {
   ;; One pass of 1 2 1 along an axis; the border of the field stays empty.
   memcpy(tmp,f,4*n)
   mut int i=stride
   while i<n-stride {
      store32_f32(f,0.25*(load32_f32(tmp,4*(i-stride))+load32_f32(tmp,4*(i+stride)))+0.5*load32_f32(tmp,4*i),4*i)
      i+=1
   }
}

fn _surface_net(ptr grid,int wide,int tall,f64 cell,int bark,bool soft,ptr out,int room) int {
   ;; The same blocks as one rounded skin: a corner in every cell the surface
   ;; runs through, a face over every edge it cuts. Returns the faces.
   def int w=wide+2,h=tall+2,n=w*w*h
   def ptr f=zalloc(4*n),tmp=malloc(4*n),at=malloc(4*n),spots=malloc(NET*room)
   if !f || !tmp || !at || !spots { free(f) free(tmp) free(at) free(spots) return 0 }
   for y in range(tall) { for z in range(wide) { for x in range(wide) {
            def int at_=(y*wide+z)*wide+x,c=load8(grid,at_)
            mut bool some=bark==1 ? c==1 : c!=0
            if some && bark==1 && y>0 && y<tall-1 && x>0 && z>0 && x<wide-1 && z<wide-1 {
               ;; Branches end inside the crown instead of piercing it.
               mut int leaves=0
               for d in [1,-1,wide,-wide,wide*wide] { if load8(grid,at_+int(d))>1 { leaves+=1 } }
               if leaves>=2 { some=false }
            }
            if some && bark==0 && c==1 {
               some=y>0 && y<tall-1 && x>0 && z>0 && x<wide-1 && z<wide-1 && load8(grid,at_+1)>1 && load8(grid,at_-1)>1 && load8(grid,at_+wide)>1 && load8(grid,at_-wide)>1
            }
            if some { store32_f32(f,1.0,4*(((y+1)*w+z+1)*w+x+1)) }
         } } }
   if soft { _soften(f,tmp,n,1) _soften(f,tmp,n,w) _soften(f,tmp,n,w*w) }
   def f64 cut=soft ? 0.31 : 0.5,mid=0.5*float(wide)
   mut int corners=0
   for y in range(h-1) { for z in range(w-1) { for x in range(w-1) {
            def int i=(y*w+z)*w+x
            store32(at,0xffffffff,4*i)
            mut int bits=0
            for k in range(8) { if load32_f32(f,4*(i+(k&1)+((k>>1)&1)*w+(k>>2)*w*w))>cut { bits=bits|(1<<k) } }
            if bits==0 || bits==255 || corners>=room { continue }
            mut f64 sx=0.0,sy=0.0,sz=0.0,m=0.0,gx=0.0,gy=0.0,gz=0.0
            for k in range(8) {
               def f64 a=load32_f32(f,4*(i+(k&1)+((k>>1)&1)*w+(k>>2)*w*w))
               gx+=(k&1)==0 ? a : -a gz+=((k>>1)&1)==0 ? a : -a gy+=(k>>2)==0 ? a : -a
               for d in range(3) {
                  if ((k>>d)&1)!=0 || ((bits>>k)&1)==((bits>>(k|(1<<d)))&1) { continue }
                  def int o=k|(1<<d)
                  def f64 b=load32_f32(f,4*(i+(o&1)+((o>>1)&1)*w+(o>>2)*w*w)),t=(cut-a)/(b-a)
                  sx+=float(k&1)+(d==0 ? t : 0.0) sz+=float((k>>1)&1)+(d==1 ? t : 0.0) sy+=float(k>>2)+(d==2 ? t : 0.0)
                  m+=1.0
               }
            }
            def f64 l=1.0/sqrt(gx*gx+gy*gy+gz*gz+0.000001)
            def ptr q=spots+NET*corners
            store32_f32(q,(float(x)-0.5+sx/m-mid)*cell,0) store32_f32(q,(float(y)-0.5+sy/m)*cell,4) store32_f32(q,(float(z)-0.5+sz/m-mid)*cell,8)
            store32_f32(q,gx*l,12) store32_f32(q,gy*l,16) store32_f32(q,gz*l,20)
            store32(at,corners,4*i) corners+=1
         } } }
   mut int faces=0,y=1
   while y<h-1 {
      for z in range(w-1) { for x in range(w-1) {
            if x==0 || z==0 { continue }
            def int i=(y*w+z)*w+x
            def bool here=load32_f32(f,4*i)>cut
            for d in range(3) {
               def int up=d==0 ? 1 : (d==1 ? w : w*w),u=d==0 ? w : (d==1 ? w*w : 1),v=d==0 ? w*w : (d==1 ? 1 : w)
               if here==(load32_f32(f,4*(i+up))>cut) || faces>=room { continue }
               def int a=load32(at,4*(i-u-v)),b=load32(at,4*(i-v)),c=load32(at,4*i),e=load32(at,4*(i-u))
               if a>=corners || b>=corners || c>=corners || e>=corners || a<0 || b<0 || c<0 || e<0 { continue }
               def ptr to=out+4*NET*faces
               memcpy(to,spots+NET*a,NET) memcpy(to+NET,spots+NET*(here ? e : b),NET)
               memcpy(to+2*NET,spots+NET*c,NET) memcpy(to+3*NET,spots+NET*(here ? b : e),NET)
               faces+=1
            }
         } }
      y+=1
   }
   free(f) free(tmp) free(at) free(spots)
   faces
}

fn _keep_net(int model,int part,ptr from,int faces) {
   def ptr p=malloc(4*NET*(faces>0 ? faces : 1))
   if p { memcpy(p,from,4*NET*faces) }
   store64(_nets,p,48*model+16*part) store64(_nets,p ? faces : 0,48*model+16*part+8)
}

fn _keep(ptr from,int count) ptr {
   def ptr p=malloc(36*(count>0 ? count : 1))
   if p { memcpy(p,from,36*count) }
   p
}

fn open() bool {
   "Model every tree. Call once, before any chunk is built."
   if _cells { return true }
   _cells=zalloc(STRIDE*MODELS)
   _heads=zalloc(HEAD*MODELS)
   _nets=zalloc(48*MODELS)
   def ptr work=malloc(4*NET*LOTS)
   if !_cells || !_heads || !_nets || !work { free(work) close() return false }
   for kind in range(KINDS) {
      for size in range(SIZES) {
         def int id=kind*SIZES+size,seed=id*97+11
         def f64 k=float(size)/float(SIZES-1)
         def ptr grid=_at(id,0)
         if kind==SPRUCE { _spruce(grid,seed,5.0+k*8.0+k*k*k*10.0) }
         elif kind==OAK { _oak(grid,seed,4.5+k*6.5+k*k*k*6.0) }
         elif kind==ACACIA { _acacia(grid,seed,4.5+4.5*k) }
         elif kind==POPLAR { _poplar(grid,seed,6.0+9.0*k) }
         elif kind==CACTUS { _cactus(grid,seed,2.0+3.0*k) }
         else { _bush(grid,seed,0.7+1.1*k) }
         _shrink(grid,_at(id,1),2)
         _shrink(grid,_at(id,2),4)
         mut int lo=TALL,hi=0
         for y in range(TALL) { for i in range(WIDE*WIDE) { if load8(grid,y*WIDE*WIDE+i)!=0 { if y<lo { lo=y } if y>hi { hi=y } } } }
         def ptr head=_heads+HEAD*id
         store64(head,lo,0) store64(head,hi,8)
         def int far=_boxes(grid,kind,work)
         store64(head,_keep(work,far),48) store64(head,far,56)
         _keep_net(id,0,work,_surface_net(grid,WIDE,TALL,0.5,1,false,work,LOTS))
         _keep_net(id,1,work,_surface_net(_at(id,1),WIDE/2,TALL/2,1.0,0,kind!=CACTUS,work,LOTS))
         _keep_net(id,2,work,_surface_net(_at(id,2),WIDE/4,TALL/4,2.0,0,false,work,LOTS))
         _crest(grid,WIDE,TALL) _crest(_at(id,1),WIDE/2,TALL/2) _crest(_at(id,2),WIDE/4,TALL/4)
         def int one=_mesh(_at(id,1),WIDE/2,TALL/2,1.0,work)
         store64(head,_keep(work,one),16) store64(head,one,24)
         def int two=_mesh(_at(id,2),WIDE/4,TALL/4,2.0,work)
         store64(head,_keep(work,two),32) store64(head,two,40)
      }
   }
   free(work)
   true
}

fn close() {
   if _heads { for i in range(MODELS) { for k in range(3) { free(load64(_heads,HEAD*i+16+16*k)) } } }
   if _nets { for i in range(MODELS*3) { free(load64(_nets,16*i)) } }
   free(_heads) free(_cells) free(_nets)
   _heads=0 _cells=0 _nets=0
}

fn pick(int seed,f64 cold,f64 dry,f64 woods,f64 lush) int {
   "The model that grows at a spot. Old trees stand in the heart of a wood, young ones along its edge."
   def f64 roll=float((seed>>4)&255)/255.0,depth=woods<0.0 ? 0.0 : (woods>1.0 ? 1.0 : woods)
   mut int size=int(9.99*roll*(0.45+0.55*depth))
   if ((seed>>18)&15)==0 && depth>0.35 { size=9-((seed>>22)&1) }
   def int kind=dry>0.30 ? CACTUS : (cold>0.18 ? SPRUCE : (dry>0.13 ? ACACIA : (lush>0.12 && ((seed>>13)&3)==0 ? POPLAR : (((seed>>12)&15)==0 ? BUSH : OAK))))
   kind*SIZES+size
}
