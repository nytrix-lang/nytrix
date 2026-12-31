;; The loose boxes: a planked wooden crate, a hard equipment case, and the
;; splintered boards a broken crate leaves. The loot chests (vault.ny) are the
;; same hard case, built from the same base and lid. Each size is modelled once in
;; its own frame and stored (solid.store); a moving box only transforms the
;; stored vertices, a resting one replays last frame's.
module core.os.render.viewer.engine.world.parts.boxes(crate,hard_case,board,case_base,case_lid,shell,RUBBER,STEEL)
use core
use core.math.physics.bvh (low,high)
use core.os.render.viewer.engine.world.parts.solid as solid

def list X=[1.0,0.0,0.0]
def list Y=[0.0,1.0,0.0]
def list Z=[0.0,0.0,1.0]

;; The most vertices one model writes; it has to fit the batch unbroken.
def int ROOM=3600

fn _tone(int k) f64 { 0.88+0.05*float((k*7+3)%5) }

;; One face of planks: n boards side by side along `across`, each a raised
;; panel with chamfered long edges, on the face at `out` from the centre.
fn _planks(list out,list across,list along,f64 reach,f64 span,f64 length,int n,f64 thick,int seed) {
   def f64 pitch=span/float(n),c=thick*0.45
   for i in range(n) {
      def f64 s=(float(i)+0.5)*pitch-span*0.5,k=_tone(seed+i)
      def list at=[float(out[0])*reach+float(across[0])*s,float(out[1])*reach+float(across[1])*s,float(out[2])*reach+float(across[2])*s]
      solid.plank_material(at,across,along,out,pitch-0.006,length,thick,c,[0.60*k,0.41*k,0.23*k,1.0],0.80)
   }
}

fn _crate_model(f64 hx,f64 hy,f64 hz) {
   def f64 base=2.0*low(hx,low(hy,hz)),beam=base*0.115,sunk=base*0.030,thick=base*0.040
   def f64 w=2.0*hx-beam,h=2.0*hy-beam,d=2.0*hz-beam
   ;; What shows in the gaps between the boards.
   def f64 core=2.0*(sunk+thick)
   solid.box_material([0.0,0.0,0.0],X,Y,Z,2.0*hx-core,2.0*hy-core,2.0*hz-core,[0.10,0.065,0.04,1.0],7,0.95)
   def f64 board=(base-beam)/4.0
   for side in [-1.0,1.0] {
      def f64 f=float(side)
      def int seed=f>0.0 ? 5 : 1
      _planks([0.0,0.0,f],X,Y,hz-sunk-thick,w,h,int(high(2.0,w/board+0.5)),thick,seed)
      _planks([f,0.0,0.0],Y,Z,hx-sunk-thick,h,d,int(high(2.0,h/board+0.5)),thick,seed+2)
      _planks([0.0,f,0.0],X,Z,hy-sunk-thick,w,d,int(high(2.0,w/board+0.5)),thick,seed+4)
   }
   ;; Twelve beams stand proud of the boards.
   def f64 e=beam*0.5,c=beam*0.14
   mut int k=0
   for a in [-1.0,1.0] {
      for b in [-1.0,1.0] {
         k+=1
         def f64 t=_tone(k)
         def list tint=[0.43*t,0.275*t,0.145*t,1.0]
         solid.bevel_material([float(a)*(hx-e),0.0,float(b)*(hz-e)],X,Y,Z,beam,2.0*hy,beam,c,tint,5,0.74)
         solid.bevel_material([0.0,float(a)*(hy-e),float(b)*(hz-e)],X,Y,Z,2.0*(hx-beam)+c,beam*0.98,beam*0.98,c,tint,5,0.74)
         solid.bevel_material([float(a)*(hx-e),float(b)*(hy-e),0.0],X,Y,Z,beam*0.98,beam*0.98,2.0*(hz-beam)+c,c,tint,5,0.74)
      }
   }
}

;; A case shell is one continuous skin: a rectangle with cut corners,
;; carried through a profile of [height, inset, tint, kind, roughness]
;; rows. Each row's finish covers the band up to the next row, so grooves,
;; seams and rims are part of the shell instead of boxes laid on it.
fn _edge(int k,f64 hx,f64 hz,f64 cut,f64 inset,int axis) f64 {
   "Corner k (0..7, counter-clockwise from +x) of the outline at `inset`: its x (axis 0) or z."
   def f64 x=hx-inset,z=hz-inset,c=high(0.002,cut-0.586*inset)
   def int q=k%8
   if axis==0 {
      if q==0 || q==7 { return x }
      if q==1 || q==6 { return x-c }
      if q==2 || q==5 { return c-x }
      return -x
   }
   if q==0 || q==3 { return z-c }
   if q==1 || q==2 { return z }
   if q==4 || q==7 { return c-z }
   -z
}

fn shell(f64 hx,f64 hz,f64 cut,list rows) {
   "Sweeps the cut-corner outline through `rows` in the current frame, from the outside up, and closes both ends."
   for i in range(rows.len-1) {
      def a=rows[i],b=rows[i+1]
      def f64 y0=float(a[0]),i0=float(a[1]),y1=float(b[0]),i1=float(b[1]),rough=float(a[4])
      def int kind=int(a[3]),paint=solid.pack(a[2])
      ;; Outward on the profile's left: radial by the rise, vertical by the inset.
      def f64 rise=y1-y0,turn=i1-i0
      for k in range(8) {
         def f64 x0=_edge(k,hx,hz,cut,i0,0),z0=_edge(k,hx,hz,cut,i0,1),x1=_edge(k+1,hx,hz,cut,i0,0),z1=_edge(k+1,hx,hz,cut,i0,1)
         def f64 x2=_edge(k+1,hx,hz,cut,i1,0),z2=_edge(k+1,hx,hz,cut,i1,1),x3=_edge(k,hx,hz,cut,i1,0),z3=_edge(k,hx,hz,cut,i1,1)
         def f64 mx=z1-z0,mz=x0-x1
         def f64 far=mx*(x0+x1)+mz*(z0+z1)>=0.0 ? 1.0 : -1.0
         def f64 len=high(1e-6,abs(mx)+abs(mz))
         solid.quad3(x0,y0,z0,x1,y0,z1,x2,y1,z2,x3,y1,z3,far*mx/len*rise,turn,far*mz/len*rise,paint,kind,rough)
      }
   }
   for end in range(2) {
      def row=rows[end==0 ? 0 : rows.len-1]
      def f64 y=float(row[0]),inset=float(row[1])
      def int paint=solid.pack(row[2])
      for k in range(8) {
         solid.tri3(0.0,y,0.0,_edge(k,hx,hz,cut,inset,0),y,_edge(k,hx,hz,cut,inset,1),_edge(k+1,hx,hz,cut,inset,0),y,_edge(k+1,hx,hz,cut,inset,1),
            0.0,end==0 ? -1.0 : 1.0,0.0,paint,int(row[3]),float(row[4]))
      }
   }
}

;; The hard case, in two parts so that a loot chest can open: a ribbed base
;; whose neck carries the lid, and the lid with its raised panel. Rubber
;; blocks on the corners, two latches, a handle at each end. `gold` gives
;; the accent line and the panel to the cases that hold the good things.
def list BODY=[0.155,0.215,0.250,1.0]
def list COVER=[0.190,0.255,0.292,1.0]
def list NECK=[0.235,0.300,0.340,1.0]
def list RUBBER=[0.052,0.060,0.070,1.0]
def list LINING=[0.110,0.135,0.150,1.0]
def list STEEL=[0.56,0.60,0.63,1.0]
def list TEAL=[0.26,0.74,0.62,1.0]
def list GOLD=[0.93,0.68,0.24,1.0]

fn _blocks(f64 hx,f64 hz,f64 y,f64 g,f64 tall) {
   for a in [-1.0,1.0] { for b in [-1.0,1.0] {
         solid.bevel_material([float(a)*(hx-g*0.5),y,float(b)*(hz-g*0.5)],X,Y,Z,g,tall,g,low(g,tall)*0.27,RUBBER,7,0.84)
      } }
}

fn case_base(f64 hx,f64 hz,f64 h,f64 s,f64 deck,bool gold) {
   "The lower part, standing on the origin, neck included. `s` is the size the fittings follow; `deck` above 0 opens a well down to that height."
   def f64 lip=high(0.004,s*0.014),x=hx-lip,z=hz-lip,c=s*0.045
   def f64 rim=h-s*0.085,line=high(0.005,s*0.026),wall=c*0.8+s*0.05
   def list tint=gold ? GOLD : TEAL
   mut list rows=[[lip,c,BODY,5,0.50],[lip+c,0.0,BODY,5,0.50],[rim-line,0.0,tint,5,0.38],[rim-line*0.8,-lip*0.55,tint,5,0.38],[rim-line*0.2,-lip*0.55,tint,5,0.38],
      [rim,0.0,BODY,5,0.50],[rim+c*0.25,c*0.8,NECK,5,0.55],[h,c*0.8,RUBBER,7,0.90]]
   if deck>0.0 { rows=rows.append([h,wall,LINING,7,0.94]).append([deck,wall+0.004,LINING,7,0.96]) }
   solid.axes([0.0,0.0,0.0],X,Y,Z)
   shell(x,z,c,rows)
   def f64 tall=rim-line-lip-2.4*c,mid=(lip+rim-line)*0.5
   for side in [-1.0,1.0] {
      def f64 f=float(side)
      for u in [-0.40,0.0,0.40] {
         solid.bevel_material([float(u)*hx,mid,f*z],X,Y,Z,s*0.085,tall,lip*1.5,lip*0.6,COVER,5,0.52)
         if u!=0.0 { solid.bevel_material([f*x,mid,float(u)*hz*1.45],X,Y,Z,lip*1.5,tall,s*0.085,lip*0.6,COVER,5,0.52) }
      }
      ;; Handle: a steel bar over a dark plate.
      def f64 wide=low(hz*0.80,0.20),y=mid+tall*0.16
      solid.bevel_material([f*x,y,0.0],X,Y,Z,lip*2.2,tall*0.36,wide,lip*0.6,RUBBER,7,0.88)
      solid.bevel_material([f*(x+lip*1.7),y+tall*0.05,0.0],X,Y,Z,lip*1.4,high(0.007,tall*0.10),wide*0.78,lip*0.5,STEEL,6,0.32)
      ;; Keepers the lid's latches close on.
      solid.bevel_material([f*hx*0.46,h-s*0.075,z],X,Y,Z,s*0.135,s*0.12,lip*2.4,lip*0.6,RUBBER,6,0.55)
   }
   def f64 g=low(s*0.19,h*0.40)
   _blocks(hx,hz,g*0.5,g,g)
}

fn case_lid(f64 hx,f64 hz,f64 lo,f64 hi,f64 s,bool gold) {
   "The lid from height `lo` to `hi`, hollow underneath."
   def f64 lip=high(0.004,s*0.014),x=hx-lip,z=hz-lip,c=low(s*0.052,(hi-lo)*0.32),wall=s*0.085,top=hi-lip
   solid.axes([0.0,0.0,0.0],X,Y,Z)
   shell(x,z,s*0.045,[[lo+(hi-lo)*0.35,wall,LINING,7,0.95],[lo,wall,RUBBER,7,0.90],[lo,c*0.5,COVER,5,0.48],[lo+c*0.5,0.0,COVER,5,0.48],[top-c,0.0,COVER,5,0.48],[top,c,COVER,5,0.48]])
   solid.bevel_material([0.0,top,0.0],X,Y,Z,x*1.28,lip*1.8,z*1.20,lip*0.8,gold ? GOLD : BODY,5,0.50)
   for side in [-1.0,1.0] {
      solid.bevel_material([float(side)*hx*0.46,lo-s*0.004,z+lip*1.4],X,Y,Z,s*0.085,s*0.13,lip*1.4,lip*0.5,STEEL,6,0.30)
   }
   def f64 g=low(s*0.19,(hi-lo)*0.98)
   _blocks(hx,hz,hi-g*0.5,g,g)
}

fn _case_model(f64 hx,f64 hy,f64 hz) {
   "The whole case, shut."
   def f64 s=2.0*low(hx,low(hy,hz)),seam=hy*0.36
   case_lid(hx,hz,seam+s*0.006,hy,s,false)
   def int from=solid.mark()
   case_base(hx,hz,seam+hy,s,0.0,false)
   solid.shift(from,0.0,-hy,0.0)
}

fn _stored(str id,f64 hx,f64 hy,f64 hz,bool wood) {
   if solid.stored(id) { return }
   solid.reserve(ROOM)
   def int started=solid.mark()
   if wood { _crate_model(hx,hy,hz) } else { _case_model(hx,hy,hz) }
   solid.store(id,started)
}

fn _draw(list p,list x,list y,list z,list half,bool near,bool wood) {
   def f64 hx=float(half[0]),hy=float(half[1]),hz=float(half[2])
   if !near {
      ;; Past 22 m the boards and fittings are under a pixel or two.
      if wood { solid.box_material(p,x,y,z,2.0*hx,2.0*hy,2.0*hz,[0.53,0.355,0.195,1.0],5,0.78) }
      else { solid.box_material(p,x,y,z,2.0*hx,2.0*hy,2.0*hz,[0.165,0.235,0.265,1.0],5,0.55) }
      return
   }
   def str id=(wood ? "crate" : "case")+to_str(half)
   _stored(id,hx,hy,hz,wood)
   solid.reserve(ROOM)
   solid.place(id,p,x,y,z)
}

fn crate(list p,list x,list y,list z,list half,bool near=true) {
   "A planked wooden crate at p with axes x, y, z and half extents `half`."
   _draw(p,x,y,z,half,near,true)
}

fn hard_case(list p,list x,list y,list z,list half,bool near=true) {
   "A hard equipment case at p with axes x, y, z and half extents `half`."
   _draw(p,x,y,z,half,near,false)
}

fn board(list p,list x,list y,list z,list half,int seed) {
   "A piece of a broken crate: weathered outside, pale where the wood split."
   def f64 hx=float(half[0]),hy=float(half[1]),hz=float(half[2]),k=_tone(seed)
   def f64 c=0.22*low(hx,low(hy,hz))*2.0
   solid.reserve(200)
   solid.bevel_material(p,x,y,z,2.0*hx,2.0*hy,2.0*hz,c,[0.58*k,0.39*k,0.215*k,1.0],5,0.82)
   ;; Splintered ends: two pale slivers past each end of the long axis.
   def int axis=hx>=hy && hx>=hz ? 0 : (hy>=hz ? 1 : 2)
   def list l=axis==0 ? x : (axis==1 ? y : z),s=axis==0 ? y : (axis==1 ? z : x),t=axis==0 ? z : (axis==1 ? x : y)
   def f64 hl=axis==0 ? hx : (axis==1 ? hy : hz),hs=axis==0 ? hy : (axis==1 ? hz : hx),ht=axis==0 ? hz : (axis==1 ? hx : hy)
   for i in range(4) {
      def f64 e=i<2 ? 1.0 : -1.0,o=(i%2)==0 ? 0.42 : -0.40
      def f64 long=0.010+0.007*float((seed*3+i*5)%4),b=e*(hl-0.004),wide=hs>=ht ? o*hs : 0.0,deep=hs>=ht ? 0.0 : o*ht
      mut list q=[]
      for v in [[b,wide-0.40*hs,deep-0.40*ht],[b,wide+0.40*hs,deep-0.40*ht],[b,wide+0.40*hs,deep+0.40*ht],[b,wide-0.40*hs,deep+0.40*ht],
         [b+e*long,wide+0.18*hs,deep+0.18*ht]] {
         q=q.append([float(p[0])+float(l[0])*float(v[0])+float(s[0])*float(v[1])+float(t[0])*float(v[2]),
               float(p[1])+float(l[1])*float(v[0])+float(s[1])*float(v[1])+float(t[1])*float(v[2]),
               float(p[2])+float(l[2])*float(v[0])+float(s[2])*float(v[1])+float(t[2])*float(v[2])])
      }
      for j in range(4) {
         def n0=q[j],n1=q[(j+1)%4]
         if e>0.0 { solid.poly_material([n0,n1,q[4]],[0.80,0.62,0.40,1.0],5,0.88) }
         else { solid.poly_material([n1,n0,q[4]],[0.80,0.62,0.40,1.0],5,0.88) }
      }
   }
}
