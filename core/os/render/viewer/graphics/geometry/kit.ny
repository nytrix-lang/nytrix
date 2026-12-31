;; Keywords: procedural hard-surface model kit robot prop panel shell axle cable mirror
;; Draw rigid jointed models from code. Every call adds one closed solid to
;; the current joint; matching solids share a material batch.
;;
;;   def k=kit.create(6)                       ; six finishes
;;   kit.on(k,5)                               ; parts now follow joint 5
;;   kit.shell(k,0,0,[[200,0,1400,40,40,12],[400,0,1400,30,30,9]])
;;   kit.axle(k,[448,1400,0],[0,0,1],34,45)
;;   kit.mirror(k,true)                        ; the same calls draw the right side
;;   def mesh=kit.mesh(k,ctx,"Robot")
;;
;; Lengths are millimetres in bind space; the glTF mesh is in metres. Solids
;; face outwards however their points are ordered.
module core.os.render.viewer.graphics.geometry.kit(create,on,mirror,shell,plate,arch,skin,block,turn,rod,ball,axle,cable,slats,point,triangle,still,mesh,FRAME,METAL,DARK)
use core
use core.math (sin,cos,sqrt,abs)
use core.math.parse.3d.gltf.builder as gb
use core.os.render.viewer.graphics.geometry.vector as v

;; Finishes an axle is built from. Order a palette to match.
def int FRAME=1
def int METAL=2
def int DARK=6
def f64 TURN=6.28318530718

fn create(int finishes,int verts=48000,int corners=150000) dict {
   "Start a model with `finishes` material batches."
   mut list lots=[]
   for i in range(finishes) {
      lots=lots.append({"p":bytes(verts*12),"n":bytes(verts*12),"j":bytes(verts*4),"i":bytes(corners*2),"count":0,"corners":0})
   }
   {"lots":lots,"bone":0,"side":1.0,"verts":verts,"corners":corners}
}

fn on(dict k,int bone) { "Attach the next solids to this joint." k["bone"]=bone }

fn mirror(dict k,bool right) { "Reflect the next solids through the YZ plane." k["side"]=right ? -1.0 : 1.0 }

fn _point(dict k,dict m,list pos,list normal) int {
   def int i=int(m["count"])
   assert(i<int(k["verts"]) && i<65535,"kit: too many points in one finish")
   def ptr p=m["p"],n=m["n"],j=m["j"]
   def f64 side=float(k["side"])
   for a in range(3) {
      def f64 s=a==0 ? side : 1.0
      store32_f32(p,s*float(pos[a])*0.001,12*i+4*a)
      store32_f32(n,s*float(normal[a]),12*i+4*a)
   }
   store32(j,int(k["bone"]),4*i)
   m["count"]=i+1
   i
}

fn _tri(dict k,dict m,int x,int y,int z) {
   def int i=int(m["corners"])
   assert(i+3<=int(k["corners"]),"kit: too many triangles in one finish")
   def ptr p=m["i"]
   def bool flip=float(k["side"])<0.0
   store16(p,x,2*i) store16(p,flip ? z : y,2*i+2) store16(p,flip ? y : z,2*i+4)
   m["corners"]=i+3
}

;; A flat convex polygon that faces away from `inside`.
fn _face(dict k,dict m,list points,list inside) {
   mut list n=[0.0,0.0,0.0]
   for i in range(2,points.len) { n=v.vadd(n,v.vcross(v.vsub(points[i-1],points[0]),v.vsub(points[i],points[0]))) }
   if v.vdot(n,n)<0.0001 { return }
   n=v.vunit(n)
   def bool out=v.vdot(n,v.vsub(points[0],inside))>=0.0
   if !out { n=v.vscale(n,-1.0) }
   def int first=int(m["count"])
   for p in points { _=_point(k,m,p,n) }
   for i in range(2,points.len) { _tri(k,m,first,first+(out ? i-1 : i),first+(out ? i : i-1)) }
}

;; `a,b` are Z,Y for a part along X; X,Z along Y; X,Y along Z.
fn _place(int axis,f64 t,f64 a,f64 b) list { axis==0 ? [t,b,a] : (axis==1 ? [a,t,b] : [a,b,t]) }

fn _middle(list points) list {
   mut list c=[0.0,0.0,0.0]
   for p in points { c=v.vadd(c,p) }
   v.vscale(c,1.0/float(points.len))
}

;; Close a run of rings that all hold the same number of points.
fn _skin(dict k,int finish,list rings) {
   def m=k["lots"][finish]
   mut list mids=[]
   for r in rings { mids=mids.append(_middle(r)) }
   for i in range(rings.len-1) {
      def list a=rings[i],b=rings[i+1]
      def mid=v.vscale(v.vadd(mids[i],mids[i+1]),0.5)
      for s in range(a.len) {
         def int n=(s+1)%a.len
         _face(k,m,[a[s],a[n],b[n],b[s]],mid)
      }
   }
   _face(k,m,rings[0],mids[1])
   _face(k,m,rings[rings.len-1],mids[rings.len-2])
}

fn shell(dict k,int finish,int axis,list rows) {
   "Eight-sided armour along X, Y or Z (axis 0,1,2). Each row is [position,centre a,centre b,half a,half b,corner cut]."
   mut list rings=[]
   for r in rows {
      def f64 t=float(r[0]),x=float(r[1]),y=float(r[2]),a=float(r[3]),b=float(r[4]),c=float(r[5])
      mut list ring=[]
      for q in [[a-c,b],[a,b-c],[a,c-b],[a-c,-b],[c-a,-b],[-a,c-b],[-a,b-c],[c-a,b]] {
         ring=ring.append(_place(axis,t,x+float(q[0]),y+float(q[1])))
      }
      rings=rings.append(ring)
   }
   _skin(k,finish,rings)
}

fn plate(dict k,int finish,int axis,list outline,f64 from,f64 to,f64 bevel=3.0,f64 taper=1.0) {
   "Extrude a convex [a,b] outline between two positions along an axis, with bevelled edges. `taper` scales the far end."
   mut f64 ca=0.0,cb=0.0
   for p in outline { ca+=float(p[0])/float(outline.len) cb+=float(p[1])/float(outline.len) }
   def f64 way=to>from ? 1.0 : -1.0
   mut list rings=[]
   for row in [[from,bevel],[from+way*bevel,0.0],[to-way*bevel,0.0],[to,bevel]] {
      mut list ring=[]
      for p in outline {
         def f64 a=float(p[0])-ca,b=float(p[1])-cb
         def f64 s=(1.0-float(row[1])/(sqrt(a*a+b*b)+0.001))*(1.0+(taper-1.0)*(float(row[0])-from)/(to-from))
         ring=ring.append(_place(axis,float(row[0]),ca+a*s,cb+b*s))
      }
      rings=rings.append(ring)
   }
   _skin(k,finish,rings)
}

fn arch(dict k,int finish,int axis,list outline,list centre,f64 thick) {
   "An open hood along an axis. Outline points are [a,b,from,to], so either end may be cut at a slant."
   mut list inner=[]
   for p in outline {
      def f64 a=float(p[0])-float(centre[0]),b=float(p[1])-float(centre[1])
      def f64 s=1.0-thick/sqrt(a*a+b*b)
      inner=inner.append([float(centre[0])+a*s,float(centre[1])+b*s])
   }
   for i in range(outline.len-1) {
      def p=outline[i],q=outline[i+1],pp=inner[i],qq=inner[i+1]
      mut list rings=[]
      for e in [2,3] {
         rings=rings.append([_place(axis,float(p[e]),float(p[0]),float(p[1])),_place(axis,float(q[e]),float(q[0]),float(q[1])),
               _place(axis,float(q[e]),float(qq[0]),float(qq[1])),_place(axis,float(p[e]),float(pp[0]),float(pp[1]))])
      }
      _skin(k,finish,rings)
   }
}

fn block(dict k,int finish,list at,list size,f64 cut=5.0,int axis=2) {
   "A box with cut corners, seen along `axis`, and softened ends."
   def list c=axis==0 ? [at[0],at[2],at[1]] : (axis==1 ? [at[1],at[0],at[2]] : [at[2],at[0],at[1]])
   def list h=axis==0 ? [size[0],size[2],size[1]] : (axis==1 ? [size[1],size[0],size[2]] : [size[2],size[0],size[1]])
   def f64 t=float(c[0]),l=float(h[0])*0.5,a=float(h[1])*0.5,b=float(h[2])*0.5
   mut f64 e=cut*0.4
   if e>l*0.6 { e=l*0.6 }
   shell(k,finish,axis,[[t-l,c[1],c[2],a-e,b-e,cut],[t-l+e,c[1],c[2],a,b,cut],[t+l-e,c[1],c[2],a,b,cut],[t+l,c[1],c[2],a-e,b-e,cut]])
}

fn turn(dict k,int finish,list at,list axis,list rows,int steps=24) {
   "Turn a [radius,offset] profile about an axis through `at`. Start and end at radius 0 to close it."
   def m=k["lots"][finish]
   def d=v.vunit(axis)
   def u=v.vunit(v.vcross(d,abs(float(d[1]))<0.9 ? [0.0,1.0,0.0] : [1.0,0.0,0.0]))
   def w=v.vcross(d,u)
   mut list spokes=[]
   for s in range(steps) {
      def f64 t=TURN*(float(s)+0.5)/float(steps)
      spokes=spokes.append(v.vmad(v.vscale(u,cos(t)),w,sin(t)))
   }
   for i in range(rows.len-1) {
      def f64 r=float(rows[i][0]),h=float(rows[i][1]),rr=float(rows[i+1][0]),hh=float(rows[i+1][1])
      def f64 fall=r-rr,run=hh-h,len=sqrt(fall*fall+run*run)
      if len<0.0001 { continue }
      def int first=int(m["count"])
      for s in spokes {
         def n=v.vmad(v.vscale(s,run/len),d,fall/len)
         _=_point(k,m,v.vmad(v.vmad(at,s,r),d,h),n)
         _=_point(k,m,v.vmad(v.vmad(at,s,rr),d,hh),n)
      }
      for s in range(steps) {
         def int a=first+2*s,b=first+2*((s+1)%steps)
         if r>0.0 { _tri(k,m,a,b,a+1) }
         if rr>0.0 { _tri(k,m,b,b+1,a+1) }
      }
   }
}

fn rod(dict k,int finish,list a,list b,f64 radius,int steps=16) {
   "A cylinder between two points with softened rims."
   def d=v.vsub(b,a)
   def f64 l=sqrt(v.vdot(d,d))
   mut f64 e=radius*0.16
   if e>2.5 { e=2.5 }
   if e>l*0.3 { e=l*0.3 }
   turn(k,finish,a,d,[[0.0,0.0],[radius-e,0.0],[radius,e],[radius,l-e],[radius-e,l],[0.0,l]],steps)
}

fn ball(dict k,int finish,list at,f64 radius,int steps=16) {
   mut list rows=[]
   def int half=steps/2
   for i in range(half+1) {
      def f64 t=0.5*TURN*float(i)/float(half)
      rows=rows.append([i==0 || i==half ? 0.0 : radius*sin(t),-radius*cos(t)])
   }
   turn(k,finish,at,[0.0,1.0,0.0],rows,steps)
}

fn axle(dict k,list at,list axis,f64 radius,f64 half,int barrel=METAL,int steps=28) {
   "A joint: one barrel with a stepped cap and a dark hub at each end."
   def f64 r=radius
   turn(k,barrel,at,axis,[[0.0,-half],[r*0.90,-half],[r,3.0-half],[r,half-3.0],[r*0.90,half],[0.0,half]],steps)
   turn(k,FRAME,at,axis,[[0.0,-half-4.0],[r*0.76,-half-4.0],[r*0.80,-half-2.0],[r*0.80,half+2.0],[r*0.76,half+4.0],[0.0,half+4.0]],steps)
   turn(k,METAL,at,axis,[[0.0,-half-7.0],[r*0.44,-half-7.0],[r*0.48,-half-5.0],[r*0.48,half+5.0],[r*0.44,half+7.0],[0.0,half+7.0]],steps)
   turn(k,DARK,at,axis,[[0.0,-half-9.0],[r*0.17,-half-9.0],[r*0.17,half+9.0],[0.0,half+9.0]],12)
}

fn cable(dict k,int finish,list a,list lift,list b,f64 radius,int parts=10,int steps=10) {
   "A hose from a to b that bows out by `lift`."
   mut list path=[]
   for i in range(parts+1) {
      def f64 t=float(i)/float(parts)
      path=path.append(v.vmad(v.vmad(a,v.vsub(b,a),t),lift,4.0*t*(1.0-t)))
   }
   def m=k["lots"][finish]
   def int first=int(m["count"])
   for i in range(path.len) {
      def d=v.vunit(v.vsub(path[i+1<path.len ? i+1 : i],path[i>0 ? i-1 : 0]))
      def u=v.vunit(v.vcross(d,abs(float(d[2]))<0.9 ? [0.0,0.0,1.0] : [1.0,0.0,0.0])),w=v.vcross(d,u)
      for s in range(steps) {
         def f64 t=TURN*float(s)/float(steps)
         def n=v.vmad(v.vscale(u,cos(t)),w,sin(t))
         _=_point(k,m,v.vmad(path[i],n,radius),n)
      }
   }
   for i in range(parts) {
      for s in range(steps) {
         def int p=first+i*steps+s,q=first+i*steps+(s+1)%steps
         _tri(k,m,p,q,p+steps) _tri(k,m,q,q+steps,p+steps)
      }
   }
}

fn slats(dict k,int finish,list at,list size,int count,f64 pitch) {
   "A column of louvres centred on `at`."
   for i in range(count) {
      block(k,finish,[at[0],float(at[1])+pitch*(float(i)-0.5*float(count-1)),at[2]],size,1.0)
   }
}

fn _slice(any src,int size) bytes {
   def bytes out=bytes(size)
   def ptr a=src,b=out
   memcpy(b,a,size)
   out
}

fn _primitive(dict ctx,dict m,int material) dict {
   def int n=int(m["count"]),c=int(m["corners"])
   def array={"target":34962}
   mut list lo=[1.0e6,1.0e6,1.0e6],hi=[-1.0e6,-1.0e6,-1.0e6]
   def ptr p=m["p"]
   def bytes weights=bytes(n*16)
   def ptr w=weights
   for i in range(n) {
      for a in range(3) {
         def f64 x=load32_f32(p,12*i+4*a)
         if x<float(lo[a]) { lo[a]=x }
         if x>float(hi[a]) { hi[a]=x }
      }
      store32_f32(w,1.0,16*i)
      for a in range(1,4) { store32(w,0,16*i+4*a) }
   }
   def attrs={"POSITION":gb.add_accessor(ctx,_slice(m["p"],n*12),5126,"VEC3",n,{"min":lo,"max":hi},array),
      "NORMAL":gb.add_accessor(ctx,_slice(m["n"],n*12),5126,"VEC3",n,{},array),
      "JOINTS_0":gb.add_accessor(ctx,_slice(m["j"],n*4),5121,"VEC4",n,{},array),
      "WEIGHTS_0":gb.add_accessor(ctx,weights,5126,"VEC4",n,{},array)}
   {"material":material,"attributes":attrs,"indices":gb.add_accessor(ctx,_slice(m["i"],c*2),5123,"SCALAR",c,{},{"target":34963})}
}

fn point(dict k,int finish,list pos,list normal) int { "Add one vertex, in mm, and return its index in the finish." _point(k,k["lots"][finish],pos,normal) }

fn triangle(dict k,int finish,int x,int y,int z) { "Join three points counter-clockwise seen from outside." _tri(k,k["lots"][finish],x,y,z) }

fn skin(dict k,int finish,list rings) { "Join closed rings of points and cap both ends." _skin(k,finish,rings) }

fn still(dict k,dict ctx,str name) int {
   "Add everything drawn so far as one node without a skin, at the scene root. Finish i uses material i."
   mut list prims=[]
   for f in range(k["lots"].len) {
      def m=k["lots"][f]
      def int n=int(m["count"]),c=int(m["corners"])
      if n==0 { continue }
      def array={"target":34962},ptr p=m["p"]
      mut list lo=[1.0e6,1.0e6,1.0e6],hi=[-1.0e6,-1.0e6,-1.0e6]
      for i in range(3*n) {
         def f64 x=load32_f32(p,4*i)
         def int a=i%3
         if x<float(lo[a]) { lo[a]=x }
         if x>float(hi[a]) { hi[a]=x }
      }
      prims=prims.append({"material":f,"attributes":{
               "POSITION":gb.add_accessor(ctx,_slice(p,n*12),5126,"VEC3",n,{"min":lo,"max":hi},array),
               "NORMAL":gb.add_accessor(ctx,_slice(m["n"],n*12),5126,"VEC3",n,{},array)},
            "indices":gb.add_accessor(ctx,_slice(m["i"],c*2),5123,"SCALAR",c,{},{"target":34963})})
   }
   def int node=gb.push(ctx["doc"],"nodes",{"name":name,"mesh":gb.push(ctx["doc"],"meshes",{"name":name,"primitives":prims})})
   _=gb.push(ctx["doc"]["scenes"][0],"nodes",node)
   node
}

fn mesh(dict k,dict ctx,str name) int {
   "Add everything drawn so far to a glTF document as one skinned mesh. Finish i uses material i."
   mut list prims=[]
   for i in range(k["lots"].len) { if int(k["lots"][i]["count"])>0 { prims=prims.append(_primitive(ctx,k["lots"][i],i)) } }
   gb.push(ctx["doc"],"meshes",{"name":name,"primitives":prims})
}
