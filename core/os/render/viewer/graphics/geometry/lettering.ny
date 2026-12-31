;; Gallery wayfinding letters: solid extruded type cut from the Quantico
;; outlines (etc/assets/fonts), cap height 6 units, 0.6 deep, so they read as
;; real 3D letters with crisp corners and true curves. The single line
;; alphabet below is the fallback when the font cannot be read.
;; A single line alphabet for gallery wayfinding. Each pair of digits is a
;; point on a 4 by 6 drafting grid. A second polyline lifts the pen.
module core.os.render.viewer.graphics.geometry.lettering(sign)
use core
use core.str as str
use core.math (sqrt,sin,cos)
use core.os.ui.font.truetype as ttf
use core.os.path as path
use core.common as cmn

mut dict glyphs={
   "A":["002640","1242"],"B":["00063645443303","3342413000"],"C":["4536160501103041"],
   "D":["00062645412000"],"E":["46060040","0333"],"F":["000646","0333"],"G":["45361605011030414323"],
   "H":["0006","4046","0343"],"I":["0646","2620","0040"],"J":["164641301001"],
   "K":["0006","460340"],"L":["060040"],"M":["0006234640"],"N":["00064046"],
   "O":["100105163645413010"],"P":["00063645443303"],"Q":["100105163645413010","2240"],
   "R":["00063645443303","2340"],"S":["453616050413334241301001"],"T":["0646","2620"],
   "U":["060110304146"],"V":["062046"],"W":["0610233046"],"X":["0640","0046"],
   "Y":["062346","2320"],"Z":["06460040"],
   "0":["100105163645413010","0145"],"1":["1526","2620","1030"],"2":["05163645440040"],
   "3":["051636454433","3342413010","0110","2333"],"4":["30360242"],"5":["460604344341301001"],
   "6":["3616050110304142331302"],"7":["064610"],"8":["130405163645443313","1302011030414233"],
   "9":["1030414536160504133344"]}

fn _stroke(str label) dict {
   "Flat single-line lettering, the fallback when the sign font cannot be read."
   mut list p=[],n=[],ix=[]
   def str word=str.upper(label)
   for i in range(word.len) {
      def f64 origin=6.5*(float(i)-0.5*float(word.len-1))-2.0
      def list strokes=glyphs.get(str.str_slice(word,i,i+1),[])
      for line in strokes {
         ;; Each stroke is a band of even width with a round disc at every
         ;; point, so joins and ends come out round and clean instead of
         ;; overlapping square caps.
         for j in range(line.len/2) {
            def int k=2*j
            def f64 x=origin+float(str.atoi(str.str_slice(line,k,k+1)))
            def f64 y=float(str.atoi(str.str_slice(line,k+1,k+2)))
            def int c=p.len/3
            p=p.append(x).append(y).append(0.0)
            n=n.append(0.0).append(0.0).append(1.0)
            for m in range(12) {
               def f64 a=0.5235987756*float(m)
               p=p.append(x+0.36*cos(a)).append(y+0.36*sin(a)).append(0.0)
               n=n.append(0.0).append(0.0).append(1.0)
            }
            for m in range(12) { ix=ix.append(c).append(c+1+m).append(c+1+(m+1)%12) }
            if j==0 { continue }
            def f64 px=origin+float(str.atoi(str.str_slice(line,k-2,k-1)))
            def f64 py=float(str.atoi(str.str_slice(line,k-1,k)))
            def f64 dx=x-px,dy=y-py
            def f64 len=sqrt(dx*dx+dy*dy)
            if len<0.001 { continue }
            def f64 u= -dy*0.36/len,v=dx*0.36/len
            def int a=p.len/3
            for point in [[px+u,py+v],[px-u,py-v],[x-u,y-v],[x+u,y+v]] {
               p=p.append(float(point[0])).append(float(point[1])).append(0.0)
               n=n.append(0.0).append(0.0).append(1.0)
            }
            ix=ix.append(a).append(a+1).append(a+2).append(a).append(a+2).append(a+3)
         }
      }
   }
   {"positions":p,"normals":n,"indices":ix}
}

mut any _font=0
mut bool _font_read=false

fn _face() any {
   if !_font_read {
      _font_read=true
      if !cmn.env_truthy("NY_SIGN_STROKE") { _font=ttf.load_path(path.resolve_repo_asset("etc/assets/fonts/quantico.ttf")) }
   }
   _font
}

fn _area(list c) f64 {
   def int n=c.len/2
   mut f64 a=0.0
   for i in range(n) {
      def int j=(i+1)%n
      a+=float(c[2*i])*float(c[2*j+1])-float(c[2*j])*float(c[2*i+1])
   }
   0.5*a
}

fn _reverse(list c) list {
   def int n=c.len/2
   mut list out=[]
   for i in range(n) { def int k=n-1-i out=out.append(c[2*k]).append(c[2*k+1]) }
   out
}

fn _inside(f64 x,f64 y,list c) bool {
   def int n=c.len/2
   mut bool hit=false
   mut int j=n-1
   for i in range(n) {
      def f64 xi=float(c[2*i]),yi=float(c[2*i+1]),xj=float(c[2*j]),yj=float(c[2*j+1])
      if (yi>y)!=(yj>y) && x<(xj-xi)*(y-yi)/(yj-yi)+xi { hit=!hit }
      j=i
   }
   hit
}

;; Proper crossing of segments ab and cd (shared end points do not count).
fn _cross(f64 ax,f64 ay,f64 bx,f64 by,f64 cx,f64 cy,f64 dx,f64 dy) bool {
   def f64 d1=(bx-ax)*(cy-ay)-(by-ay)*(cx-ax),d2=(bx-ax)*(dy-ay)-(by-ay)*(dx-ax)
   def f64 d3=(dx-cx)*(ay-cy)-(dy-cy)*(ax-cx),d4=(dx-cx)*(by-cy)-(dy-cy)*(bx-cx)
   ((d1>0.000001 && d2< -0.000001) || (d1< -0.000001 && d2>0.000001)) && ((d3>0.000001 && d4< -0.000001) || (d3< -0.000001 && d4>0.000001))
}

fn _blocked(f64 ax,f64 ay,f64 bx,f64 by,list rings) bool {
   for c in rings {
      def int n=c.len/2
      for i in range(n) {
         def int j=(i+1)%n
         if _cross(ax,ay,bx,by,float(c[2*i]),float(c[2*i+1]),float(c[2*j]),float(c[2*j+1])) { return true }
      }
   }
   false
}

;; Cut a hole into its outline along the shortest unobstructed bridge from
;; the hole's rightmost point, so one ring can be ear-clipped.
fn _bridge(list outer,list hole,list others) list {
   def int hn=hole.len/2,on=outer.len/2
   mut int hi=0
   for i in range(hn) { if float(hole[2*i])>float(hole[2*hi]) { hi=i } }
   def f64 hx=float(hole[2*hi]),hy=float(hole[2*hi+1])
   mut int best= -1
   mut f64 bd=1.0e30
   mut list rings=[]
   for r in others { rings=rings.append(r) }
   rings=rings.append(outer)
   rings=rings.append(hole)
   for i in range(on) {
      def f64 ox=float(outer[2*i]),oy=float(outer[2*i+1])
      def f64 d=(ox-hx)*(ox-hx)+(oy-hy)*(oy-hy)
      if d<bd && !_blocked(hx,hy,ox,oy,rings) { bd=d best=i }
   }
   if best<0 { return outer }
   mut list out=[]
   for i in range(best+1) { out=out.append(outer[2*i]).append(outer[2*i+1]) }
   for k in range(hn+1) { def int i=(hi+k)%hn out=out.append(hole[2*i]).append(hole[2*i+1]) }
   out=out.append(outer[2*best]).append(outer[2*best+1])
   for i in range(best+1,on) { out=out.append(outer[2*i]).append(outer[2*i+1]) }
   out
}

fn _in_tri(f64 px,f64 py,f64 ax,f64 ay,f64 bx,f64 by,f64 cx,f64 cy) bool {
   def f64 d1=(bx-ax)*(py-ay)-(by-ay)*(px-ax),d2=(cx-bx)*(py-by)-(cy-by)*(px-bx),d3=(ax-cx)*(py-cy)-(ay-cy)*(px-cx)
   d1>=0.0 && d2>=0.0 && d3>=0.0
}

;; Ear clipping of one counter-clockwise ring; triangles as ring indices.
fn _earclip(list ring) list {
   mut list idx=[]
   for i in range(ring.len/2) { idx=idx.append(i) }
   mut list tris=[]
   mut int guard=0
   while idx.len>3 && guard<idx.len*idx.len+16 {
      guard+=1
      mut bool cut=false
      def int n=idx.len
      for k in range(n) {
         def int a=int(idx[(k+n-1)%n]),b=int(idx[k]),c=int(idx[(k+1)%n])
         def f64 ax=float(ring[2*a]),ay=float(ring[2*a+1]),bx=float(ring[2*b]),by=float(ring[2*b+1]),cx=float(ring[2*c]),cy=float(ring[2*c+1])
         if (bx-ax)*(cy-by)-(by-ay)*(cx-bx)<=0.0000001 { continue }
         mut bool ear=true
         for m in idx {
            def int v=int(m)
            if v==a || v==b || v==c { continue }
            def f64 px=float(ring[2*v]),py=float(ring[2*v+1])
            ;; Bridge seams repeat points: a copy of a corner is not inside.
            if (px==ax && py==ay) || (px==bx && py==by) || (px==cx && py==cy) { continue }
            if _in_tri(px,py,ax,ay,bx,by,cx,cy) { ear=false break }
         }
         if !ear { continue }
         tris=tris.append([a,b,c])
         mut list next=[]
         for m in range(n) { if m!=k { next=next.append(idx[m]) } }
         idx=next
         cut=true
         break
      }
      if !cut { break }
   }
   if idx.len==3 { tris=tris.append([int(idx[0]),int(idx[1]),int(idx[2])]) }
   tris
}

fn _solid(any face,str word,bool flat) dict {
   mut list p=[],n=[],ix=[]
   def f64 px_em=100.0
   ;; Cap height of the face at 100 px sets the scale: 6 units, as the
   ;; stroke alphabet, so every sign keeps its size.
   def int cap=ttf.get_glyph_index(face,72)
   def capc=ttf.get_glyph_contours(face,100,cap)
   mut f64 top=70.0
   if capc.len>0 {
      top=0.0
      for c in capc { for j in range(c.len/2) { if float(c[2*j+1])>top { top=float(c[2*j+1]) } } }
   }
   if top<=0.0001 { top=70.0 }
   def f64 k=6.0/top,depth=0.6
   mut list advance=[]
   mut f64 total=0.0
   for i in range(word.len) {
      def int gi=ttf.get_glyph_index(face,ord(str.str_slice(word,i,i+1)))
      def hm=ttf.get_hmetrics(face,gi,100)
      def f64 a=(is_list(hm) && hm.len>0 ? float(hm[0]) : 50.0)*k+0.35
      advance=advance.append(a)
      total+=a
   }
   mut f64 pen= -0.5*total
   for i in range(word.len) {
      def int gi=ttf.get_glyph_index(face,ord(str.str_slice(word,i,i+1)))
      def raw=ttf.get_glyph_contours(face,100,gi)
      ;; Scale, and sort into outlines (counter-clockwise) and holes.
      mut list rings=[]
      for c in raw {
         mut list q=[]
         for j in range(c.len/2) { q=q.append(pen+float(c[2*j])*k).append(float(c[2*j+1])*k) }
         if q.len>=6 { rings=rings.append(q) }
      }
      mut list outers=[],holes=[]
      for a in range(rings.len) {
         def ra=rings[a]
         if ra.len<6 { continue }
         mut int depthn=0
         for b in range(rings.len) { if b!=a && _inside(float(ra[0]),float(ra[1]),rings[b]) { depthn+=1 } }
         if depthn%2==0 { outers=outers.append(_area(ra)>0.0 ? ra : _reverse(ra)) }
         else { holes=holes.append(_area(ra)<0.0 ? ra : _reverse(ra)) }
      }
      ;; Side walls of every ring, flat shaded so the corners stay sharp.
      mut list walls=[]
      for r in outers { walls=walls.append(r) }
      for r in holes { walls=walls.append(r) }
      for ring in walls {
         if flat { break }
         def int m=ring.len/2
         for j in range(m) {
            def int jn=(j+1)%m
            def f64 x0=float(ring[2*j]),y0=float(ring[2*j+1]),x1=float(ring[2*jn]),y1=float(ring[2*jn+1])
            def f64 dx=x1-x0,dy=y1-y0
            def f64 l=sqrt(dx*dx+dy*dy)
            if l<0.00001 { continue }
            def int base=p.len/3
            for v in [[x0,y0,0.0],[x1,y1,0.0],[x1,y1,depth],[x0,y0,depth]] {
               p=p.append(float(v[0])).append(float(v[1])).append(float(v[2]))
               n=n.append(dy/l).append(-dx/l).append(0.0)
            }
            ix=ix.append(base).append(base+1).append(base+2).append(base).append(base+2).append(base+3)
         }
      }
      ;; Faces: each outline with its own holes bridged in, ear-clipped,
      ;; front at z=depth facing +z, back at z=0 facing -z.
      for o in outers {
         mut list mine=[]
         for h in holes { if _inside(float(h[0]),float(h[1]),o) { mine=mine.append(h) } }
         mut list ring=o
         ;; Rightmost holes first, so later bridges see the earlier cuts.
         mut list left=mine
         while left.len>0 {
            mut int pick=0
            mut f64 far= -1.0e30
            for t in range(left.len) {
               def h=left[t]
               for j in range(h.len/2) { if float(h[2*j])>far { far=float(h[2*j]) pick=t } }
            }
            mut list rest=[]
            for t in range(left.len) { if t!=pick { rest=rest.append(left[t]) } }
            ring=_bridge(ring,left[pick],rest)
            left=rest
         }
         def tris=_earclip(ring)
         def int m=ring.len/2
         for side in [0,1] {
            if flat && side==1 { break }
            def int base=p.len/3
            def f64 z=side==0 ? depth : 0.0
            for j in range(m) {
               p=p.append(float(ring[2*j])).append(float(ring[2*j+1])).append(z)
               n=n.append(0.0).append(0.0).append(side==0 ? 1.0 : -1.0)
            }
            for t in tris {
               if side==0 { ix=ix.append(base+int(t[0])).append(base+int(t[1])).append(base+int(t[2])) }
               else { ix=ix.append(base+int(t[0])).append(base+int(t[2])).append(base+int(t[1])) }
            }
         }
      }
      pen+=float(advance[i])
   }
   {"positions":p,"normals":n,"indices":ix}
}

fn sign(str label,bool flat=false) dict {
   "Solid lettering in XY: front face toward +z, 0.6 units deep, cap height 6,
   centered horizontally with its baseline at y=0. Flat signs keep only the visible front."
   def face=_face()
   def str word=str.upper(label)
   if !is_dict(face) { return _stroke(label) }
   def out=_solid(face,word,flat)
   if out["indices"].len==0 { return _stroke(label) }
   out
}
