;; Keywords: debug contact sheet software raster headless placement pose view
;; Headless contact sheets. Draw any triangles, lines and points from any side
;; into tiles of one PNG, without a window or a GPU. Made for placement, pose,
;; collision and mesh debugging, where one picture has to show every angle.
module core.os.render.viewer.base.diagnostics.sheet(create,destroy,view,mesh,tree,line,dot,axes,ball,text,save,VIEWS)
use core
use core.str as str
use core.math (sqrt,sin,cos,floor)
use core.tbuf (f64buf_new,f64buf_load,f64buf_store,i32buf_new,i32buf_load,i32buf_store)
use core.math.physics.bvh as tri
use core.math.parse.img.png as png
use core.os (file_write)

;; Direction from the target to the eye. +Z is towards the viewer of "front".
def VIEWS={"front":[0.0,0.08,1.0],"back":[0.0,0.08,-1.0],"right":[1.0,0.08,0.0],"left":[-1.0,0.08,0.0],
   "top":[0.0,1.0,0.01],"under":[0.0,-1.0,0.01],"three":[0.70,0.35,0.75],"rear":[-0.70,0.35,-0.75]}
def int SCALE=2

;; 3x5 glyphs, 15 bits, top row first.
def GLYPHS={"0":31599,"1":11415,"2":29671,"3":29647,"4":23497,"5":31183,"6":31215,"7":29330,"8":31727,"9":31695,
   "a":11245,"b":27566,"c":14627,"d":27502,"e":31143,"f":31140,"g":14699,"h":23533,"i":29847,"j":4714,"k":23469,"l":18727,"m":24429,
   "n":27501,"o":11114,"p":27556,"q":11123,"r":27565,"s":14478,"t":29842,"u":23407,"v":23402,"w":23421,"x":23213,"y":23186,"z":29351,
   "-":448,".":2,":":1040,"_":7,"/":4772,"+":1488,"=":3640,"%":21157}

fn create(int columns,int rows,int width=430,int height=430,list ground=[0.085,0.095,0.115]) dict {
   def int w=columns*width*SCALE,h=rows*height*SCALE
   def ptr colour=i32buf_new(w*h+1),depth=f64buf_new(w*h+1)
   def int fill=_pack(float(ground[0]),float(ground[1]),float(ground[2]))
   for i in range(w*h) { i32buf_store(colour,i,fill) f64buf_store(depth,i,-1.0e30) }
   {"w":w,"h":h,"colour":colour,"depth":depth,"tw":width*SCALE,"th":height*SCALE,"columns":columns,"cam":f64buf_new(24)}
}

fn destroy(dict s) { for key in ["colour","depth","cam"] { def ptr p=s[key] free(p) } }

fn _pack(f64 r,f64 g,f64 b) int {
   def int x=int(_unit(r)*255.0+0.5),y=int(_unit(g)*255.0+0.5),z=int(_unit(b)*255.0+0.5)
   x|(y<<8)|(z<<16)
}

fn _unit(f64 v) f64 { v<0.0 ? 0.0 : (v>1.0 ? 1.0 : v) }

;; Select tile `slot` and aim an orthographic camera at `target`. `reach` is
;; half the visible height in world units. `from` is a VIEWS name or a vector.
fn view(dict s,int slot,any from,list target,f64 reach,str label="") {
   def list e=is_str(from) ? VIEWS[from] : from
   def f64 ex=float(e[0]),ey=float(e[1]),ez=float(e[2])
   def f64 n=1.0/sqrt(ex*ex+ey*ey+ez*ez)
   def f64 x=ex*n,y=ey*n,z=ez*n
   def f64 flat=sqrt(x*x+z*z)
   def f64 rx=flat>0.000001 ? z/flat : 1.0,rz=flat>0.000001 ? -x/flat : 0.0
   def ptr c=s["cam"]
   def list rows=[rx,0.0,rz,y*rz,z*rx-x*rz,-y*rx,x,y,z,float(target[0]),float(target[1]),float(target[2])]
   for i in range(12) { f64buf_store(c,i,float(rows[i])) }
   def int tw=int(s["tw"]),th=int(s["th"]),columns=int(s["columns"])
   f64buf_store(c,12,float((slot%columns)*tw)) f64buf_store(c,13,float((slot/columns)*th))
   f64buf_store(c,14,float(th)*0.5/reach)
   if label.len>0 { text(s,8,8,label) }
}

fn _put(ptr colour,ptr depth,int at,f64 z,int value) {
   if z>f64buf_load(depth,at) { f64buf_store(depth,at,z) i32buf_store(colour,at,value) }
}

fn _triangle(dict s,f64 ax,f64 ay,f64 az,f64 bx,f64 by,f64 bz,f64 cx,f64 cy,f64 cz,f64 r,f64 g,f64 b) {
   def ptr c=s["cam"]
   def ptr colour=s["colour"]
   def ptr depth=s["depth"]
   def int w=int(s["w"]),tw=int(s["tw"]),th=int(s["th"])
   def f64 ox=f64buf_load(c,9),oy=f64buf_load(c,10),oz=f64buf_load(c,11),k=f64buf_load(c,14)
   def f64 x0=f64buf_load(c,12),y0=f64buf_load(c,13)
   def f64 mx=x0+float(tw)*0.5,my=y0+float(th)*0.5
   def f64 r0=f64buf_load(c,0),r2=f64buf_load(c,2),u0=f64buf_load(c,3),u1=f64buf_load(c,4),u2=f64buf_load(c,5)
   def f64 e0=f64buf_load(c,6),e1=f64buf_load(c,7),e2=f64buf_load(c,8)
   def f64 pax=ax-ox,pay=ay-oy,paz=az-oz,pbx=bx-ox,pby=by-oy,pbz=bz-oz,pcx=cx-ox,pcy=cy-oy,pcz=cz-oz
   def f64 sax=mx+k*(pax*r0+paz*r2),say=my-k*(pax*u0+pay*u1+paz*u2),da=pax*e0+pay*e1+paz*e2
   def f64 sbx=mx+k*(pbx*r0+pbz*r2),sby=my-k*(pbx*u0+pby*u1+pbz*u2),db=pbx*e0+pby*e1+pbz*e2
   def f64 scx=mx+k*(pcx*r0+pcz*r2),scy=my-k*(pcx*u0+pcy*u1+pcz*u2),dc=pcx*e0+pcy*e1+pcz*e2
   def f64 area=(sbx-sax)*(scy-say)-(scx-sax)*(sby-say)
   if area<0.000001 && area> -0.000001 { return }
   ;; Two-sided light: a key from the upper right plus a fill from the eye.
   mut f64 nx=(pby-pay)*(pcz-paz)-(pbz-paz)*(pcy-pay),ny=(pbz-paz)*(pcx-pax)-(pbx-pax)*(pcz-paz),nz=(pbx-pax)*(pcy-pay)-(pby-pay)*(pcx-pax)
   def f64 n=1.0/sqrt(nx*nx+ny*ny+nz*nz+1.0e-30)
   def f64 face=(nx*e0+ny*e1+nz*e2)*n
   def f64 turn=face<0.0 ? -n : n
   nx=nx*turn ny=ny*turn nz=nz*turn
   def f64 key=nx*0.40+ny*0.80+nz*0.45
   def f64 light=0.24+0.40*(key>0.0 ? key : 0.0)+0.46*(face<0.0 ? -face : face)
   def int value=_pack(r*light,g*light,b*light)
   def f64 fx0=_least(sax,sbx,scx),fx1= -_least(-sax,-sbx,-scx),fy0=_least(say,sby,scy),fy1= -_least(-say,-sby,-scy)
   def f64 lx=fx0<x0 ? x0 : fx0,hx=fx1>x0+float(tw-1) ? x0+float(tw-1) : fx1
   def f64 ly=fy0<y0 ? y0 : fy0,hy=fy1>y0+float(th-1) ? y0+float(th-1) : fy1
   if hx<lx || hy<ly { return }
   def f64 inv=1.0/area
   mut int y=int(ly)
   def int ye=int(hy)+1,xs=int(lx),xe=int(hx)+1
   def int right=int(x0)+tw,bottom=int(y0)+th
   while y<=ye && y<bottom {
      def f64 qy=float(y)+0.5
      mut int x=xs
      while x<=xe && x<right {
         def f64 qx=float(x)+0.5
         def f64 v=((qx-sax)*(scy-say)-(scx-sax)*(qy-say))*inv
         def f64 t=((sbx-sax)*(qy-say)-(qx-sax)*(sby-say))*inv
         if v>=0.0 && t>=0.0 && v+t<=1.0 { _put(colour,depth,y*w+x,da+(db-da)*v+(dc-da)*t,value) }
         x+=1
      }
      y+=1
   }
}

fn _least(f64 a,f64 b,f64 c) f64 { def f64 m=a<b ? a : b return m<c ? m : c }

;; Draw indexed triangles. `paint` maps a face to an entry of `colours`.
fn mesh(dict s,ptr p,ptr index,int faces,list colours,any paint=0) {
   def ptr shade=paint ? paint : 0
   for f in range(faces) {
      def list q=colours[shade ? i32buf_load(shade,f)%colours.len : 0]
      def int a=i32buf_load(index,f*3)*3,b=i32buf_load(index,f*3+1)*3,c=i32buf_load(index,f*3+2)*3
      _triangle(s,f64buf_load(p,a),f64buf_load(p,a+1),f64buf_load(p,a+2),f64buf_load(p,b),f64buf_load(p,b+1),f64buf_load(p,b+2),
         f64buf_load(p,c),f64buf_load(p,c+1),f64buf_load(p,c+2),float(q[0]),float(q[1]),float(q[2]))
   }
}

;; Draw a physics collision tree.
fn tree(dict s,ptr t,list q) {
   for f in range(tri.face_count(t)) {
      def int k=tri.face(t,f)
      _triangle(s,tri.read_f(t,k),tri.read_f(t,k+1),tri.read_f(t,k+2),tri.read_f(t,k+3),tri.read_f(t,k+4),tri.read_f(t,k+5),
         tri.read_f(t,k+6),tri.read_f(t,k+7),tri.read_f(t,k+8),float(q[0]),float(q[1]),float(q[2]))
   }
}

;; Lines and dots draw on top of everything, so hidden contacts stay visible.
fn line(dict s,list a,list b,list q,int thick=2) {
   def ptr c=s["cam"]
   def ptr colour=s["colour"]
   def ptr depth=s["depth"]
   def int w=int(s["w"]),tw=int(s["tw"]),th=int(s["th"]),x0=int(f64buf_load(c,12)),y0=int(f64buf_load(c,13))
   def p=_project(c,a,tw,th),r=_project(c,b,tw,th)
   def f64 ax=float(p[0]),ay=float(p[1]),dx=float(r[0])-ax,dy=float(r[1])-ay
   def f64 reach=sqrt(dx*dx+dy*dy)
   def int steps=int(reach)+1,value=_pack(float(q[0]),float(q[1]),float(q[2]))
   for i in range(steps+1) {
      def f64 t=float(i)/float(steps)
      def int x=int(ax+dx*t),y=int(ay+dy*t)
      for oy in range(thick) { for ox in range(thick) {
            if x+ox>=x0 && x+ox<x0+tw && y+oy>=y0 && y+oy<y0+th { _put(colour,depth,(y+oy)*w+x+ox,1.0e20,value) }
         } }
   }
}

fn _project(ptr c,list a,int tw,int th) list {
   def f64 x=float(a[0])-f64buf_load(c,9),y=float(a[1])-f64buf_load(c,10),z=float(a[2])-f64buf_load(c,11),k=f64buf_load(c,14)
   [f64buf_load(c,12)+float(tw)*0.5+k*(x*f64buf_load(c,0)+z*f64buf_load(c,2)),
      f64buf_load(c,13)+float(th)*0.5-k*(x*f64buf_load(c,3)+y*f64buf_load(c,4)+z*f64buf_load(c,5))]
}

fn dot(dict s,list at,list q,int size=8) {
   def ptr c=s["cam"]
   def f64 d=float(size)*0.5/f64buf_load(c,14)
   def list side=[f64buf_load(c,0)*d,0.0,f64buf_load(c,2)*d]
   line(s,[float(at[0])-float(side[0]),float(at[1]),float(at[2])-float(side[2])],[float(at[0])+float(side[0]),float(at[1]),float(at[2])+float(side[2])],q,size)
}

fn axes(dict s,list at,list x,list y,list z,f64 length) {
   def list all=[[x,[1.0,0.25,0.2]],[y,[0.35,0.95,0.3]],[z,[0.3,0.55,1.0]]]
   for a in all {
      def list d=a[0]
      line(s,at,[float(at[0])+float(d[0])*length,float(at[1])+float(d[1])*length,float(at[2])+float(d[2])*length],a[1],3)
   }
}

fn ball(dict s,list at,f64 radius,list q) {
   def f64 x=float(at[0]),y=float(at[1]),z=float(at[2])
   for i in range(6) { for j in range(10) {
         def list p=[]
         mut list ring=[]
         for corner in [[i,j],[i+1,j],[i+1,j+1],[i,j+1]] {
            def f64 a=float(corner[0])*0.5235987755982988,b=float(corner[1])*0.6283185307179586
            ring=ring.append([x+radius*sin(a)*cos(b),y+radius*cos(a),z+radius*sin(a)*sin(b)])
         }
         for t in [[0,1,2],[0,2,3]] {
            def list a=ring[t[0]],b=ring[t[1]],c=ring[t[2]]
            _triangle(s,float(a[0]),float(a[1]),float(a[2]),float(b[0]),float(b[1]),float(b[2]),float(c[0]),float(c[1]),float(c[2]),float(q[0]),float(q[1]),float(q[2]))
         }
      } }
}

;; Tile-local text in output pixels.
fn text(dict s,int x,int y,str label,list q=[1.0,0.80,0.38]) {
   def ptr c=s["cam"]
   def ptr colour=s["colour"]
   def ptr depth=s["depth"]
   def int w=int(s["w"]),h=int(s["h"]),value=_pack(float(q[0]),float(q[1]),float(q[2])),cell=2*SCALE
   mut int px=int(f64buf_load(c,12))+x*SCALE
   def int py=int(f64buf_load(c,13))+y*SCALE
   def str low=str.lower(label)
   for i in range(low.len) {
      def int bits=int(GLYPHS.get(low[i],0))
      for row in range(5) { for column in range(3) {
            if ((bits>>(14-row*3-column))&1)==1 {
               for oy in range(cell) { for ox in range(cell) {
                     def int ax=px+column*cell+ox,ay=py+row*cell+oy
                     if ax<w && ay<h { _put(colour,depth,ay*w+ax,2.0e20,value) }
                  } }
            }
         } }
      px+=4*cell
   }
}

fn save(dict s,str path) bool {
   def int w=int(s["w"])/SCALE,h=int(s["h"])/SCALE,wide=int(s["w"])
   def ptr colour=s["colour"]
   def bytes out=bytes(w*h*3)
   def ptr p=out
   def int area=SCALE*SCALE
   for y in range(h) { for x in range(w) {
         mut int r=0,g=0,b=0
         for oy in range(SCALE) { for ox in range(SCALE) {
               def int v=i32buf_load(colour,(y*SCALE+oy)*wide+x*SCALE+ox)
               r+=v&255 g+=(v>>8)&255 b+=(v>>16)&255
            } }
         def int k=(y*w+x)*3
         store8(p,r/area,k) store8(p,g/area,k+1) store8(p,b/area,k+2)
      } }
   def data=png.encode({"width":w,"height":h,"channels":3,"data":out,"filter":0})
   if !data { return false }
   match file_write(path,data) { ok(n) -> { _=n return true } err(e) -> { _=e return false } }
}
