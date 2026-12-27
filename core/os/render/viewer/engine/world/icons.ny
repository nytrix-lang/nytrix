;; Keywords: weapon icon preview hud svg software raster glb side view
;; Weapon icons for the play HUD, made from each weapon's own model on first
;; use and cached as PNG: a side view (muzzle to the right) rasterised with a
;; depth buffer at 3x and filtered down, a white body shaded by facing, crease
;; lines where the surface turns sharply, a dark outline and alpha outside, so
;; a tint colours it. Attachments (Gravity, Gates, Grapple, Launcher) have
;; no icon of their own. `svg` writes the same view as vector polygons.
module core.os.render.viewer.engine.world.icons(png_file,svg,names,CELL_W,CELL_H)
use core
use core.math (sqrt,floor)
use core.str as cstr
use core.tbuf (f64buf_new,f64buf_load,f64buf_store,i32buf_new,i32buf_load,i32buf_store)
use core.os (file_read,file_write,file_exists)
use core.os.path as path
use core.math.parse.img.png as png
use core.math.parse.3d.gltf as gltf
use core.math.parse.3d.gltf.geometry as geometry

;; Raise when the look changes, so cached icons are redrawn.
def int EDITION=1
def int CELL_W=192
def int CELL_H=72
def int SS=3
def int PAD=6

fn names() list { ["Pulse","Relay","Fan","Ridge","Katana","AK-12"] }

fn _sources(str name) list {
   if name=="Pulse" { return ["Mk23"] }
   if name=="Relay" { return ["Mk18"] }
   if name=="Fan" { return ["FAL"] }
   if name=="Ridge" { return ["FAL","Scope"] }
   if name=="Katana" { return [name] }
   if name=="AK-12" { return ["Ak12"] }
   []
}

fn _model(str stem) str { path.resolve_repo_asset("etc/assets/models/"+stem+".glb") }

fn _size(str file) int { match file_read(file) { ok(text) -> { return len(text) } err(e) -> { _=e return 0 } } }

;; Triangles as a flat list of 9 floats each, in model space.
fn _append_model(list tris,str file) list {
   mut list out=tris
   if !file_exists(file) { return out }
   def data=gltf.load_gltf_file(file)
   if !is_dict(data) || !data.contains("gltf") { return out }
   def s=geometry.soup(data)
   def ptr p=s["points"]
   def ptr ix=s["index"]
   for f in range(int(s["faces"])) {
      for k in range(3) {
         def int at=i32buf_load(ix,f*3+k)*3
         out=out.append(f64buf_load(p,at)) out=out.append(f64buf_load(p,at+1)) out=out.append(f64buf_load(p,at+2))
      }
   }
   geometry.release(s)
   out
}

fn _cross(list a,list b) list {
   [float(a[1])*float(b[2])-float(a[2])*float(b[1]),float(a[2])*float(b[0])-float(a[0])*float(b[2]),float(a[0])*float(b[1])-float(a[1])*float(b[0])]
}

fn _unit(list a) list {
   def f64 l=sqrt(float(a[0])*float(a[0])+float(a[1])*float(a[1])+float(a[2])*float(a[2]))
   if l<1e-12 { return [0.0,0.0,0.0] }
   [float(a[0])/l,float(a[1])/l,float(a[2])/l]
}

fn _triangles(str name) list {
   mut list tris=[]
   for stem in _sources(name) { tris=_append_model(tris,_model(stem)) }
   tris
}

;; Screen fit: x = -z (muzzle right), y = -y (up).
fn _fit(list tris,str name,int w,int h,int pad) list {
   mut f64 x0=1.0e30,x1= -1.0e30,y0=1.0e30,y1= -1.0e30
   def int n=tris.len/3
   for i in range(n) {
      def f64 sx=0.0-float(tris[i*3+2]),sy=0.0-float(tris[i*3+1])
      if sx<x0 { x0=sx } if sx>x1 { x1=sx }
   }
   for i in range(n) {
      def f64 sx=0.0-float(tris[i*3+2]),sy=0.0-float(tris[i*3+1])
      if sy<y0 { y0=sy } if sy>y1 { y1=sy }
   }
   def f64 kx=float(w-2*pad)/(x1-x0>1e-6 ? x1-x0 : 1.0),ky=float(h-2*pad)/(y1-y0>1e-6 ? y1-y0 : 1.0)
   def f64 k=kx<ky ? kx : ky
   [k,(x0+x1)*0.5,(y0+y1)*0.5,float(w)*0.5,float(h)*0.5]
}

fn _shade(list nrm) f64 {
   mut f64 lam=float(nrm[0])*0.62+float(nrm[1])*0.72+float(nrm[2])*0.30
   if lam<0.0 { lam=0.0 } if lam>1.0 { lam=1.0 }
   0.70+0.30*lam
}

fn _normal(list tris,int t) list {
   def int o=t*9
   def f64 ax=float(tris[o]),ay=float(tris[o+1]),az=float(tris[o+2])
   def f64 ux=float(tris[o+3])-ax,uy=float(tris[o+4])-ay,uz=float(tris[o+5])-az
   def f64 vx=float(tris[o+6])-ax,vy=float(tris[o+7])-ay,vz=float(tris[o+8])-az
   mut f64 nx=uy*vz-uz*vy,ny=uz*vx-ux*vz,nz=ux*vy-uy*vx
   def f64 l=sqrt(nx*nx+ny*ny+nz*nz)
   if l<1e-12 { return [1.0,0.0,0.0] }
   ;; Face the camera on +X.
   mut f64 sgn=1.0/l
   if nx<0.0 { sgn=0.0-sgn }
   [nx*sgn,ny*sgn,nz*sgn]
}

;; RGBA bytes of one icon cell, or nil when there is no model.
fn _bake(str name) bytes {
   def tris=_triangles(name)
   def int count=tris.len/9
   if count==0 { return bytes(0) }
   def int w=CELL_W*SS,h=CELL_H*SS
   def fit=_fit(tris,name,w,h,PAD*SS)
   def f64 k=float(fit[0]),cx=float(fit[1]),cy=float(fit[2]),hw=float(fit[3]),hh=float(fit[4])
   def ptr depth=f64buf_new(w*h+1),nb=f64buf_new(w*h*3+3)
   def ptr hit=i32buf_new(w*h+1)
   for i in range(w*h) { f64buf_store(depth,i,-1.0e30) i32buf_store(hit,i,0) }
   for t in range(count) {
      def int o=t*9
      def f64 ax=(0.0-float(tris[o+2])-cx)*k+hw,ay=(0.0-float(tris[o+1])-cy)*k+hh,az=float(tris[o])
      def f64 bx=(0.0-float(tris[o+5])-cx)*k+hw,by=(0.0-float(tris[o+4])-cy)*k+hh,bz=float(tris[o+3])
      def f64 qx=(0.0-float(tris[o+8])-cx)*k+hw,qy=(0.0-float(tris[o+7])-cy)*k+hh,qz=float(tris[o+6])
      def f64 d=(bx-ax)*(qy-ay)-(by-ay)*(qx-ax)
      if d<1e-9 && d> -1e-9 { continue }
      mut int px0=int(floor(ax<bx ? (ax<qx ? ax : qx) : (bx<qx ? bx : qx)))
      mut int px1=int(floor(ax>bx ? (ax>qx ? ax : qx) : (bx>qx ? bx : qx)))+1
      mut int py0=int(floor(ay<by ? (ay<qy ? ay : qy) : (by<qy ? by : qy)))
      mut int py1=int(floor(ay>by ? (ay>qy ? ay : qy) : (by>qy ? by : qy)))+1
      if px0<0 { px0=0 } if py0<0 { py0=0 } if px1>w-1 { px1=w-1 } if py1>h-1 { py1=h-1 }
      if px1<px0 || py1<py0 { continue }
      def list tn=_normal(tris,t)
      for py in range(py0,py1+1) {
         def f64 sy=float(py)+0.5
         for px in range(px0,px1+1) {
            def f64 sx=float(px)+0.5
            def f64 w1=((sx-ax)*(qy-ay)-(sy-ay)*(qx-ax))/d
            def f64 w2=((bx-ax)*(sy-ay)-(by-ay)*(sx-ax))/d
            def f64 w0=1.0-w1-w2
            if w0< -1e-6 || w1< -1e-6 || w2< -1e-6 { continue }
            def f64 z=w0*az+w1*bz+w2*qz
            def int at=py*w+px
            if z>f64buf_load(depth,at) {
               f64buf_store(depth,at,z) i32buf_store(hit,at,1)
               f64buf_store(nb,at*3,float(tn[0])) f64buf_store(nb,at*3+1,float(tn[1])) f64buf_store(nb,at*3+2,float(tn[2]))
            }
         }
      }
   }
   ;; Style at full size, then a premultiplied box filter down to the cell.
   def int out_n=CELL_W*CELL_H
   def ptr acc=f64buf_new(out_n*4+4)
   for i in range(out_n*4) { f64buf_store(acc,i,0.0) }
   def int ring=SS
   for py in range(h) {
      for px in range(w) {
         def int at=py*w+px
         mut f64 r=0.04,g=0.05,b=0.07,a=0.0
         if i32buf_load(hit,at)==1 {
            def list pn=[f64buf_load(nb,at*3),f64buf_load(nb,at*3+1),f64buf_load(nb,at*3+2)]
            mut f64 s=_shade(pn)
            mut f64 dn=0.0
            if px>0 && i32buf_load(hit,at-1)==1 {
               def f64 dot=float(pn[0])*f64buf_load(nb,at*3-3)+float(pn[1])*f64buf_load(nb,at*3-2)+float(pn[2])*f64buf_load(nb,at*3-1)
               if 1.0-dot>dn { dn=1.0-dot }
            }
            if py>0 && i32buf_load(hit,at-w)==1 {
               def int up=(at-w)*3
               def f64 dot=float(pn[0])*f64buf_load(nb,up)+float(pn[1])*f64buf_load(nb,up+1)+float(pn[2])*f64buf_load(nb,up+2)
               if 1.0-dot>dn { dn=1.0-dot }
            }
            mut f64 crease=(dn-0.25)*3.0
            if crease<0.0 { crease=0.0 } if crease>1.0 { crease=1.0 }
            s=s*(1.0-0.45*crease)
            r=s*0.96 g=s*0.98 b=s a=1.0
         } else {
            ;; Dark rim: any covered pixel within `ring`.
            mut bool near=false
            for oy in range(0-ring,ring+1) {
               def int yy=py+oy
               if yy<0 || yy>=h { continue }
               for ox in range(0-ring,ring+1) {
                  def int xx=px+ox
                  if xx<0 || xx>=w { continue }
                  if i32buf_load(hit,yy*w+xx)==1 { near=true break }
               }
               if near { break }
            }
            if near { a=0.85 }
         }
         if a<=0.0 { continue }
         def int cell=(py/SS)*CELL_W+px/SS
         f64buf_store(acc,cell*4,f64buf_load(acc,cell*4)+r*a)
         f64buf_store(acc,cell*4+1,f64buf_load(acc,cell*4+1)+g*a)
         f64buf_store(acc,cell*4+2,f64buf_load(acc,cell*4+2)+b*a)
         f64buf_store(acc,cell*4+3,f64buf_load(acc,cell*4+3)+a)
      }
   }
   def bytes out=bytes(out_n*4)
   def ptr q=out
   def f64 area=float(SS*SS)
   for i in range(out_n) {
      def f64 a=f64buf_load(acc,i*4+3)
      if a<=0.0 { store8(q,0,i*4) store8(q,0,i*4+1) store8(q,0,i*4+2) store8(q,0,i*4+3) continue }
      for c in range(3) {
         mut int v=int(f64buf_load(acc,i*4+c)/a*255.0+0.5)
         if v>255 { v=255 }
         store8(q,v,i*4+c)
      }
      mut int va=int(a/area*255.0+0.5)
      if va>255 { va=255 }
      store8(q,va,i*4+3)
   }
   free(depth) free(nb) free(hit) free(acc)
   out
}

fn _key(str name) str {
   mut str sizes=""
   for stem in _sources(name) { sizes=sizes+"-"+to_str(_size(_model(stem))) }
   "icon-"+name+sizes+"-"+to_str(EDITION)+".png"
}

fn png_file(str name) str {
   "The icon's PNG in the cache, made from the model on first use; empty when there is no model."
   if _sources(name).len==0 { return "" }
   def str file=path.join(path.cache_dir(),_key(name))
   if file_exists(file) { return file }
   def pixels=_bake(name)
   if len(pixels)!=CELL_W*CELL_H*4 { return "" }
   def data=png.encode({"width":CELL_W,"height":CELL_H,"channels":4,"data":pixels,"filter":-1})
   if !data { return "" }
   match file_write(file,data) { ok(n) -> { _=n return file } err(e) -> { _=e return "" } }
}

fn _hex(int v) str {
   def str digits="0123456789abcdef"
   digits.slice(v/16,v/16+1)+digits.slice(v%16,v%16+1)
}

fn svg(str name,str file,int width=192,int height=72) bool {
   "Write the icon as SVG polygons, back to front, shaded by facing."
   def tris=_triangles(name)
   def int count=tris.len/9
   if count==0 { return false }
   def fit=_fit(tris,name,width,height,PAD)
   def f64 k=float(fit[0]),cx=float(fit[1]),cy=float(fit[2]),hw=float(fit[3]),hh=float(fit[4])
   ;; Depth buckets: the camera is on +X, so larger x is nearer.
   mut f64 lo=1.0e30,hi= -1.0e30
   for t in range(count) {
      def int o=t*9
      def f64 z=(float(tris[o])+float(tris[o+3])+float(tris[o+6]))/3.0
      if z<lo { lo=z } if z>hi { hi=z }
   }
   def int buckets=512
   mut list order=[]
   for i in range(buckets) { order=order.append([]) }
   def f64 span=hi-lo>1e-9 ? hi-lo : 1.0
   for t in range(count) {
      def int o=t*9
      def f64 z=(float(tris[o])+float(tris[o+3])+float(tris[o+6]))/3.0
      mut int bk=int((z-lo)/span*float(buckets-1))
      if bk<0 { bk=0 } if bk>buckets-1 { bk=buckets-1 }
      order[bk]=order[bk].append(t)
   }
   mut list parts=["<svg xmlns=\"http://www.w3.org/2000/svg\" width=\""+to_str(width)+"\" height=\""+to_str(height)+"\" viewBox=\"0 0 "+to_str(width)+" "+to_str(height)+"\">\n"]
   for bk in range(buckets) {
      def list items=order[bk]
      for t in items {
         def int o=int(t)*9
         def f64 ax=(0.0-float(tris[o+2])-cx)*k+hw,ay=(0.0-float(tris[o+1])-cy)*k+hh
         def f64 bx=(0.0-float(tris[o+5])-cx)*k+hw,by=(0.0-float(tris[o+4])-cy)*k+hh
         def f64 qx=(0.0-float(tris[o+8])-cx)*k+hw,qy=(0.0-float(tris[o+7])-cy)*k+hh
         def f64 d=(bx-ax)*(qy-ay)-(by-ay)*(qx-ax)
         if d<0.0001 && d> -0.0001 { continue }
         if ax<0.0 && bx<0.0 && qx<0.0 { continue }
         def int g=int(_shade(_normal(tris,int(t)))*235.0)
         def str c="#"+_hex(g)+_hex(g)+_hex(g)
         parts=parts.append("<polygon points=\""+_num(ax)+","+_num(ay)+" "+_num(bx)+","+_num(by)+" "+_num(qx)+","+_num(qy)+"\" fill=\""+c+"\" stroke=\""+c+"\" stroke-width=\"0.3\"/>\n")
      }
   }
   parts=parts.append("</svg>\n")
   match file_write(file,cstr.join(parts,"")) { ok(n) -> { _=n return true } err(e) -> { _=e return false } }
}

fn _num(f64 v) str {
   def int t=int(v*100.0+(v<0.0 ? -0.5 : 0.5))
   def int whole=t/100
   mut int frac=t%100
   mut str sign=""
   if t<0 { sign="-" frac=0-frac }
   def int w=whole<0 ? 0-whole : whole
   sign+to_str(w)+"."+(frac<10 ? "0" : "")+to_str(frac)
}
