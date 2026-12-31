;; Keywords: procedural solid modelling frame lathe loft pocket prism ring
;; Drafting tools for the props: turned, lofted and extruded solids with
;; pockets cut in their faces. Lengths are mm; storage is geometry/kit.ny.
;;
;; A frame is [origin, a, b, n] with n = a x b. A flat outline is a list of
;; [a,b] points, counter-clockwise seen from +n, and `place` puts it in space.
module core.os.render.viewer.play.props.draft(frame,upright,along,place,face,cap,ring,loft,prism,sleeve,box,lathe,facet,slot,strap,hoop,rod,oct,poly,rect,both,paint,begin)
use core
use core.math (sin,cos,sqrt,atan2,abs,pow)
use core.math.parse.3d.gltf.builder as gb
use core.os.render.viewer.graphics.geometry.kit as kit
use core.os.render.viewer.graphics.geometry.vector as v

def f64 TURN=6.28318530717958648

fn frame(list origin,list a,list b) list { "A plane through `origin`, facing a x b." [origin,a,b,v.vcross(a,b)] }

fn upright(f64 x=0.0,f64 y=0.0,f64 z=0.0) list { "Axis +Y; angles start at +Z and turn towards +X." frame([x,y,z],[0.0,0.0,1.0],[1.0,0.0,0.0]) }

fn along(f64 x=0.0,f64 y=0.0,f64 z=0.0) list { "Axis -Z, the way a muzzle points; angles start at the top and turn towards +X." frame([x,y,z],[0.0,1.0,0.0],[1.0,0.0,0.0]) }

fn _at(list fr,f64 a,f64 b,f64 h) list {
   def list o=fr[0],u=fr[1],w=fr[2],n=fr[3]
   [float(o[0])+a*float(u[0])+b*float(w[0])+h*float(n[0]),float(o[1])+a*float(u[1])+b*float(w[1])+h*float(n[1]),float(o[2])+a*float(u[2])+b*float(w[2])+h*float(n[2])]
}

fn place(list fr,list outline,f64 h=0.0) list {
   "The outline as points in space, `h` above the frame."
   mut list out=[]
   for p in outline { out=out.append(_at(fr,float(p[0]),float(p[1]),h)) }
   out
}

;; Outlines -----------------------------------------------------------------
fn rect(f64 a0,f64 b0,f64 a1,f64 b1) list { [[a0,b0],[a1,b0],[a1,b1],[a0,b1]] }

fn oct(f64 a,f64 b,f64 ha,f64 hb,f64 cut) list {
   "A rectangle of half size ha, hb around a, b with its corners cut."
   [[a+ha,b+cut-hb],[a+ha,b+hb-cut],[a+ha-cut,b+hb],[a+cut-ha,b+hb],[a-ha,b+hb-cut],[a-ha,b+cut-hb],[a+cut-ha,b-hb],[a+ha-cut,b-hb]]
}

fn poly(int steps,f64 radius,f64 turn=0.0,f64 a=0.0,f64 b=0.0) list {
   mut list out=[]
   for s in range(steps) {
      def f64 t=TURN*(float(s)+turn)/float(steps)
      out=out.append([a+radius*cos(t),b+radius*sin(t)])
   }
   out
}

fn both(list half,f64 middle=0.0) list {
   "Close a right-hand outline, listed upwards, with its mirror image about a = middle."
   mut list out=[]
   for p in half { out=out.append([middle+float(p[0]),float(p[1])]) }
   mut int i=half.len-1
   while i>=0 {
      if float(half[i][0])!=0.0 { out=out.append([middle-float(half[i][0]),float(half[i][1])]) }
      i-=1
   }
   out
}

;; Surfaces -----------------------------------------------------------------
fn _newell(list pts) list {
   mut f64 x=0.0,y=0.0,z=0.0
   def list o=pts[0],s=pts[1]
   def f64 ox=float(o[0]),oy=float(o[1]),oz=float(o[2])
   mut f64 ax=float(s[0])-ox,ay=float(s[1])-oy,az=float(s[2])-oz
   for i in range(2,pts.len) {
      def list p=pts[i]
      def f64 bx=float(p[0])-ox,by=float(p[1])-oy,bz=float(p[2])-oz
      x+=ay*bz-az*by y+=az*bx-ax*bz z+=ax*by-ay*bx
      ax=bx ay=by az=bz
   }
   def f64 l=sqrt(x*x+y*y+z*z)
   l<1.0e-7 ? [] : [x/l,y/l,z/l]
}

fn _reversed(list pts) list {
   mut list out=[]
   mut int i=pts.len-1
   while i>=0 { out=out.append(pts[i]) i-=1 }
   out
}

fn _near(list a,list b) bool {
   def f64 x=float(a[0])-float(b[0]),y=float(a[1])-float(b[1]),z=float(a[2])-float(b[2])
   x*x+y*y+z*z<1.0e-8
}

fn face(dict k,int f,list points) {
   "A flat convex polygon, counter-clockwise from outside. Repeated points are dropped."
   mut list pts=[]
   for p in points { if pts.len==0 || !_near(p,pts[pts.len-1]) { pts=pts.append(p) } }
   mut int size=pts.len
   if size>1 && _near(pts[0],pts[size-1]) { size-=1 }
   if size<3 { return }
   def n=_newell(pts)
   if n.len==0 { return }
   mut int first=0
   for i in range(size) {
      def int id=kit.point(k,f,pts[i],n)
      if i==0 { first=id }
   }
   for i in range(2,size) { kit.triangle(k,f,first,first+i-1,first+i) }
}

fn cap(dict k,int f,list pts) {
   "A flat polygon that may be hollow-sided (cut into ears)."
   def n=_newell(pts)
   if n.len==0 { return }
   mut list left=[]
   mut int first=0
   for i in range(pts.len) {
      def int id=kit.point(k,f,pts[i],n)
      if i==0 { first=id }
      left=left.append(i)
   }
   mut int i=0,idle=0
   while left.len>3 && idle<=left.len {
      def int size=left.len,ia=int(left[i%size]),ib=int(left[(i+1)%size]),ic=int(left[(i+2)%size])
      def a=pts[ia],b=pts[ib],c=pts[ic]
      def f64 turn=v.vdot(v.vcross(v.vsub(b,a),v.vsub(c,b)),n)
      mut bool ear=turn> -1.0e-6
      if turn>1.0e-6 {
         for q in left {
            def int iq=int(q)
            if !ear || iq==ia || iq==ib || iq==ic { continue }
            def p=pts[iq]
            if v.vdot(v.vcross(v.vsub(b,a),v.vsub(p,a)),n)>1.0e-6 && v.vdot(v.vcross(v.vsub(c,b),v.vsub(p,b)),n)>1.0e-6 && v.vdot(v.vcross(v.vsub(a,c),v.vsub(p,c)),n)>1.0e-6 { ear=false }
         }
      }
      if ear {
         if turn>1.0e-6 { kit.triangle(k,f,first+ia,first+ib,first+ic) }
         mut list rest=[]
         for q in left { if int(q)!=ib { rest=rest.append(q) } }
         left=rest
         idle=0
         i=i%left.len
      } else { i+=1 idle+=1 }
   }
   if left.len==3 { kit.triangle(k,f,first+int(left[0]),first+int(left[1]),first+int(left[2])) }
}

fn _angles(list pts,list mid,list n) list {
   mut list e=[]
   mut list out=[]
   mut f64 last=0.0
   for p in pts {
      def d=v.vsub(p,mid)
      if e.len==0 { e=v.vunit(v.vsub(d,v.vscale(n,v.vdot(d,n)))) }
      def w=v.vcross(n,e)
      mut f64 t=atan2(v.vdot(d,w),v.vdot(d,e))
      while t<last-0.000001 { t+=TURN }
      out=out.append(t)
      last=t
   }
   out
}

fn ring(dict k,int f,list outer,list inner,list shade=[]) {
   "The flat band between an outline and a convex hole, both counter-clockwise. `shade` overrides the normals: [outer list, inner list]."
   def list n=_newell(outer)
   def int no=outer.len,ni=inner.len
   mut list mid=[0.0,0.0,0.0]
   for p in inner { mid=v.vmad(mid,p,1.0/float(ni)) }
   ;; Start the hole at the point nearest to the outline's first corner.
   def aim=v.vunit(v.vsub(outer[0],mid))
   mut int start=0
   mut f64 best= -1.0e9
   for i in range(ni) {
      def f64 d=v.vdot(v.vunit(v.vsub(inner[i],mid)),aim)
      if d>best+1.0e-9 { best=d start=i }
   }
   mut list turned=[]
   for i in range(ni) { turned=turned.append(inner[(start+i)%ni]) }
   def list ao=_angles(outer,mid,n)
   mut list ai=_angles(turned,mid,n)
   def e=v.vunit(v.vsub(outer[0],mid)),s=v.vunit(v.vsub(turned[0],mid))
   def f64 lead=atan2(v.vdot(v.vcross(e,s),n),v.vdot(e,s))
   mut list po=[],pi=[]
   for i in range(no) { po=po.append(kit.point(k,f,outer[i],shade.len==2 ? shade[0][i] : n)) }
   for i in range(ni) { pi=pi.append(kit.point(k,f,turned[i],shade.len==2 ? shade[1][(start+i)%ni] : n)) }
   mut int o=0,j=0
   while o<no || j<ni {
      def f64 fo=o<no ? float(ao[o])+(o+1<no ? float(ao[o+1]) : float(ao[0])+TURN) : 1.0e9
      def f64 fi=j<ni ? 2.0*lead+float(ai[j])+(j+1<ni ? float(ai[j+1]) : float(ai[0])+TURN) : 1.0e9
      mut bool out=fo<=fi
      ;; Never bridge a notch in the outline.
      if !out && o<no { out=v.vdot(v.vcross(v.vsub(outer[(o+1)%no],outer[o]),v.vsub(turned[(j+1)%ni],outer[o])),n)<0.0 }
      if out {
         kit.triangle(k,f,int(po[o%no]),int(po[(o+1)%no]),int(pi[j%ni]))
         o+=1
      } else {
         kit.triangle(k,f,int(po[o%no]),int(pi[(j+1)%ni]),int(pi[j%ni]))
         j+=1
      }
   }
}

fn loft(dict k,int f,list loops,bool first=true,bool last=true) {
   "Skin a run of outlines that hold the same number of points, counter-clockwise seen from the end they run to."
   for i in range(loops.len-1) {
      def list a=loops[i],b=loops[i+1]
      for s in range(a.len) {
         def int t=(s+1)%a.len
         face(k,f,[a[s],a[t],b[t],b[s]])
      }
   }
   if first { cap(k,f,_reversed(loops[0])) }
   if last { cap(k,f,loops[loops.len-1]) }
}

fn prism(dict k,int f,list fr,list outline,f64 from,f64 to,list open=[]) {
   "Extrude an outline along the frame's normal. Sides listed in `open` are left out."
   def list a=place(fr,outline,from),b=place(fr,outline,to)
   for s in range(a.len) {
      if open.contains(s) { continue }
      def int t=(s+1)%a.len
      face(k,f,[a[s],a[t],b[t],b[s]])
   }
   cap(k,f,_reversed(a))
   cap(k,f,b)
}

fn sleeve(dict k,int f,list fr,list outline,list hole,f64 from,f64 to) {
   "A prism with a hole through it. The hole's own wall is left out: a tube fills it."
   def list a=place(fr,outline,from),b=place(fr,outline,to)
   loft(k,f,[a,b],false,false)
   ring(k,f,b,place(fr,hole,to))
   ring(k,f,_reversed(a),_reversed(place(fr,hole,from)))
}

fn box(dict k,int f,list lo,list hi) {
   prism(k,f,frame([0.0,0.0,0.0],[1.0,0.0,0.0],[0.0,1.0,0.0]),rect(float(lo[0]),float(lo[1]),float(hi[0]),float(hi[1])),float(lo[2]),float(hi[2]))
}

fn _slope(list a,list b) list {
   def f64 dr=float(b[0])-float(a[0]),dh=float(b[1])-float(a[1])
   def f64 l=sqrt(dr*dr+dh*dh)
   l<1.0e-9 ? [0.0,0.0] : [dh/l,-dr/l]
}

;; The normal at one end of a profile step, blended over soft corners.
fn _blend(list own,list next) list {
   if float(own[0])*float(next[0])+float(own[1])*float(next[1])<0.50 { return own }
   def f64 r=float(own[0])+float(next[0]),h=float(own[1])+float(next[1]),l=sqrt(r*r+h*h)
   [r/l,h/l]
}

fn lathe(dict k,int f,list fr,int steps,list rows,f64 turn=0.0,int soft=0) {
   "Turn a [radius, height] profile about the frame's normal. The solid lies to the left of the profile: up the outside, down a bore. `soft` 1 shades it round, 2 also rounds the profile."
   mut list spokes=[]
   for s in range(steps) {
      def f64 t=TURN*(float(s)+turn)/float(steps)
      spokes=spokes.append(v.vmad(v.vscale(fr[1],cos(t)),fr[2],sin(t)))
   }
   for i in range(rows.len-1) {
      def f64 r=float(rows[i][0]),h=float(rows[i][1]),rr=float(rows[i+1][0]),hh=float(rows[i+1][1])
      def lo=v.vmad(fr[0],fr[3],h),hi=v.vmad(fr[0],fr[3],hh)
      if soft>0 {
         def own=_slope(rows[i],rows[i+1])
         if float(own[0])==0.0 && float(own[1])==0.0 { continue }
         mut list na=own,nb=own
         if soft>1 {
            if i>0 { na=_blend(own,_slope(rows[i-1],rows[i])) }
            nb=i+2<rows.len ? _blend(own,_slope(rows[i+1],rows[i+2])) : (rr==0.0 ? [0.0,1.0] : own)
         }
         mut list ids=[]
         for s in spokes {
            ids=ids.append(kit.point(k,f,v.vmad(lo,s,r),v.vmad(v.vscale(s,float(na[0])),fr[3],float(na[1]))))
            ids=ids.append(kit.point(k,f,v.vmad(hi,s,rr),v.vmad(v.vscale(s,float(nb[0])),fr[3],float(nb[1]))))
         }
         for s in range(steps) {
            def int a=int(ids[2*s]),b=int(ids[2*((s+1)%steps)])
            if r>0.0 { kit.triangle(k,f,a,b,b+1) }
            if rr>0.0 { kit.triangle(k,f,a,b+1,a+1) }
         }
      } elif r==0.0 || rr==0.0 {
         ;; A flat end is one polygon.
         mut list disc=[]
         def bool top=rr==0.0
         for s in range(steps) { disc=disc.append(v.vmad(top ? lo : hi,spokes[top ? s : steps-1-s],top ? r : rr)) }
         if h==hh { face(k,f,disc) } else {
            for s in range(steps) { face(k,f,[disc[s],disc[(s+1)%steps],top ? hi : lo]) }
         }
      } else {
         for s in range(steps) {
            def a=spokes[s],b=spokes[(s+1)%steps]
            face(k,f,[v.vmad(lo,a,r),v.vmad(lo,b,r),v.vmad(hi,b,rr),v.vmad(hi,a,rr)])
         }
      }
   }
}

fn facet(list fr,int steps,int side,f64 radius) list {
   "The frame on one flat of a turned part: a runs around it, b along the axis."
   def f64 t=TURN*(float(side)+0.5)/float(steps),flat=radius*cos(0.5*TURN/float(steps))
   def n=v.vmad(v.vscale(fr[1],cos(t)),fr[2],sin(t)),a=v.vmad(v.vscale(fr[1],-sin(t)),fr[2],cos(t))
   [v.vmad(fr[0],n,flat),a,fr[3],n]
}

fn slot(dict k,int f,int inside,list fr,list cell,list hole,list floor,f64 depth) {
   "Fill `cell` with a pocket cut in it. `floor` is the hole's outline at the bottom."
   def list rim=place(fr,hole),low=place(fr,floor,-depth)
   ring(k,f,place(fr,cell),rim)
   loft(k,f,[rim,low],false,false)
   face(k,inside,low)
}

fn strap(dict k,int f,list fr,list outer,list inner,f64 from,f64 to) {
   "A bent strip: outer and inner edges as matching points, listed so that the strip lies to their left."
   for i in range(outer.len-1) {
      def list o=place(fr,[outer[i],outer[i+1]],from),oo=place(fr,[outer[i],outer[i+1]],to)
      def list n=place(fr,[inner[i],inner[i+1]],from),nn=place(fr,[inner[i],inner[i+1]],to)
      face(k,f,[o[0],o[1],oo[1],oo[0]])
      face(k,f,[n[1],n[0],nn[0],nn[1]])
      face(k,f,[oo[0],oo[1],nn[1],nn[0]])
      face(k,f,[o[1],o[0],n[0],n[1]])
   }
   for i in [0,outer.len-1] {
      def list a=place(fr,[outer[i],inner[i]],from),b=place(fr,[outer[i],inner[i]],to)
      if i==0 { face(k,f,[a[1],a[0],b[0],b[1]]) } else { face(k,f,[a[0],a[1],b[1],b[0]]) }
   }
}

fn hoop(dict k,int f,list fr,f64 radius,f64 wire,f64 high,int steps,int sides,f64 turn=0.0) {
   "A closed ring of wire around the frame's normal; `wire` and `high` are its half sizes across and along."
   mut list rows=[]
   for i in range(sides+1) {
      def f64 t=TURN*float(i%sides)/float(sides)
      rows=rows.append([radius+wire*cos(t),high*sin(t)])
   }
   lathe(k,f,fr,steps,rows,turn)
}

fn rod(dict k,int f,list a,list b,f64 radius,int steps,f64 turn=0.0) {
   "A plain cylinder between two points."
   def n=v.vunit(v.vsub(b,a))
   def u=v.vunit(v.vsub(abs(float(n[1]))<0.9 ? [0.0,1.0,0.0] : [0.0,0.0,1.0],v.vscale(n,abs(float(n[1]))<0.9 ? float(n[1]) : float(n[2]))))
   def fr=frame(a,u,v.vcross(n,u))
   def d=v.vsub(b,a)
   lathe(k,f,fr,steps,[[0.0,0.0],[radius,0.0],[radius,sqrt(v.vdot(d,d))],[0.0,sqrt(v.vdot(d,d))]],turn)
}

;; Models -------------------------------------------------------------------
fn _linear(int c) f64 {
   def f64 x=float(c)/255.0
   x<=0.04045 ? x/12.92 : float(pow((x+0.055)/1.055,2.4))
}

fn paint(str name,int r,int g,int b,f64 metallic=0.0,f64 rough=0.6,f64 alpha=1.0) dict {
   "A plain finish from an sRGB colour (0..255)."
   def out={"name":name,"doubleSided":true,"pbrMetallicRoughness":{"baseColorFactor":[_linear(r),_linear(g),_linear(b),alpha],"metallicFactor":metallic,"roughnessFactor":rough}}
   if alpha<1.0 { out["alphaMode"]="BLEND" }
   out
}

fn begin(str name,list finishes) dict {
   "An empty document that holds the finishes a model is drawn with."
   def ctx=gb.document("Nytrix / "+name)
   ctx["doc"]["materials"]=finishes
   ctx
}
