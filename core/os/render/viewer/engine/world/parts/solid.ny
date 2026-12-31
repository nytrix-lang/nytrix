;; Batch solid world primitives separately from UI and translucent particles.
module core.os.render.viewer.engine.world.parts.solid(begin_cache,end_cache,mark,keep,replay,vertex,vertex_material,grid_buffer,emit_grid,grid_material,pack,triangles,quad,box,line,box_material,quad_material,bevel_material,plank_material,poly_material,axes,tri3,quad3,shift,reserve,store,stored,place,line_material,proof_material_layout,flush,release)
use core
use core.math (abs,sqrt)
use core.os.render as gfx
use core.os.render.viewer.base.shared (store_vertex64_typed,OFF_X,OFF_Y,OFF_Z,OFF_NX,OFF_NY,OFF_NZ,OFF_U2,OFF_V2)
use core.os.render.viewer.graphics.geometry.vector as v
use core.math.physics.bvh (low,high)

mut ptr _grid=0
mut int _grid_capacity=0
mut int _grid_count=0
mut ptr _buffer=0
mut int _used=0
mut ptr _blue=0
mut ptr _amber=0
mut ptr _third=0
mut list _keys=[]
mut bool _overflow=false
def int LIMIT=12288

fn flush(bool opaque=true) {
   if _used>0 { gfx.draw_effect_vertices(_buffer,_used,opaque) _flushes+=1 }
   _used=0
}

;; Retained runs. A prop whose inputs (its key) did not change since the
;; last frame replays the vertices it wrote then, in the same order and
;; with the same batch splits, instead of rebuilding them. id -> [key,
;; vertices, count, capacity].
mut dict _runs={}
mut int _flushes=0

fn mark() int {
   "Start a run: pass the result to keep once its vertices are written."
   (_flushes<<16)|_used
}

fn keep(any id,list key,int start) {
   "Remember the vertices written since mark under id and key."
   ;; A batch flushed inside the run: its first part is gone; rebuild next time.
   if (start>>16)!=_flushes { return }
   def int from=start&65535
   def int n=_used-from
   if n<0 { return }
   def old=_runs.get(id,0)
   mut ptr buf=0
   mut int cap=0
   if is_list(old) { buf=old[1] cap=int(old[3]) }
   if n>cap {
      if buf { free(buf) }
      cap=n
      buf=malloc(cap*gfx.VERTEX_STRIDE)
      if !buf { _runs[id]=0 return }
   }
   if n>0 { __copy_mem(buf,_buffer+from*gfx.VERTEX_STRIDE,n*gfx.VERTEX_STRIDE) }
   _runs[id]=[key,buf,n,cap]
}

fn replay(any id,list key) bool {
   "Write the run kept under id again when its key is unchanged; false means build it (mark/keep)."
   def e=_runs.get(id,0)
   if !is_list(e) || e[0]!=key { return false }
   def ptr src=e[1]
   def int n=int(e[2])
   if n>0 && !_buffer { _buffer=malloc(LIMIT*gfx.VERTEX_STRIDE) }
   if n>0 && !_buffer { return false }
   mut int done=0
   while done<n {
      if _used==LIMIT { _overflow=true flush() }
      def int room=LIMIT-_used
      def int take=n-done<room ? n-done : room
      __copy_mem(_buffer+_used*gfx.VERTEX_STRIDE,src+done*gfx.VERTEX_STRIDE,take*gfx.VERTEX_STRIDE)
      _used+=take
      done+=take
   }
   true
}

fn reserve(int n) {
   "Start a new batch unless n more vertices fit in this one, so a run stays whole."
   if _used+n>LIMIT { _overflow=true flush() }
}

fn shift(int start,f64 x,f64 y,f64 z) {
   "Move what was written since mark; the run must have been reserved."
   if (start>>16)!=_flushes { return }
   for i in range(start&65535,_used) {
      def ptr at=_buffer+i*gfx.VERTEX_STRIDE
      store32_f32(at,load32_f32(at,OFF_X)+x,OFF_X) store32_f32(at,load32_f32(at,OFF_Y)+y,OFF_Y) store32_f32(at,load32_f32(at,OFF_Z)+z,OFF_Z)
   }
}

fn stored(any id) bool {
   "True when a shape is stored under id."
   is_list(_runs.get(id,0))
}

fn store(any id,int start) {
   "Keep what was written since mark as a shape for place, and take it out of the batch."
   keep(id,[],start)
   if (start>>16)==_flushes { _used=start&65535 }
}

fn place(any id,list p,list x,list y,list z) {
   "Write a stored shape at p, its own axes turned onto x, y and z."
   def e=_runs.get(id,0)
   if !is_list(e) { return }
   def ptr src=e[1]
   def int n=int(e[2])
   if n<=0 || n>LIMIT { return }
   reserve(n)
   def ptr dst=_buffer+_used*gfx.VERTEX_STRIDE
   __copy_mem(dst,src,n*gfx.VERTEX_STRIDE)
   def f64 px=float(p[0]),py=float(p[1]),pz=float(p[2])
   def f64 xx=float(x[0]),xy=float(x[1]),xz=float(x[2])
   def f64 yx=float(y[0]),yy=float(y[1]),yz=float(y[2])
   def f64 zx=float(z[0]),zy=float(z[1]),zz=float(z[2])
   for i in range(n) {
      def ptr v=dst+i*gfx.VERTEX_STRIDE
      def f64 a=float(load32_f32(v,OFF_X)),b=float(load32_f32(v,OFF_Y)),c=float(load32_f32(v,OFF_Z))
      store32_f32(v,px+a*xx+b*yx+c*zx,OFF_X)
      store32_f32(v,py+a*xy+b*yy+c*zy,OFF_Y)
      store32_f32(v,pz+a*xz+b*yz+c*zz,OFF_Z)
      def f64 l=float(load32_f32(v,OFF_NX)),m=float(load32_f32(v,OFF_NY)),o=float(load32_f32(v,OFF_NZ))
      store32_f32(v,l*xx+m*yx+o*zx,OFF_NX)
      store32_f32(v,l*xy+m*yy+o*zy,OFF_NY)
      store32_f32(v,l*xz+m*yz+o*zz,OFF_NZ)
   }
   _used+=n
}

fn release() {
   if _grid { free(_grid) _grid=0 }
   _grid_capacity=0 _grid_count=0
   if _blue { free(_blue) }
   if _amber { free(_amber) }
   if _third { free(_third) }
   _blue=0 _amber=0 _third=0 _keys=[]
   if _buffer { free(_buffer) }
   _buffer=0 _used=0
   ;; Runs have both string names and negative numeric body IDs. Release
   ;; the buffers directly, without coercing mixed keys on a second lookup.
   for e in _runs.values() {
      if is_list(e) && e[1] { free(e[1]) }
   }
   _runs={}
}

;; A cache hit replays only the opaque destination buffer. Local crates,
;; rims, tools and the depth test still run on every frame.
;; Written as an `if` since the ternary over two module ptr globals boxed both
;; arms, and resolved `_blue` to lighting.ny's private `fn _blue` (fixed in the
;; lowering 2026-12-22; lang/modules/module.nshape module_ptr_global_ternary).
fn _slot_buffer(int slot) ptr {
   if slot==0 { return _blue }
   if slot==2 { return _third }
   _amber
}

fn begin_cache(int slot,list key) bool {
   flush()
   _overflow=false
   if _keys.len<3 { _keys=[[],[],[]] }
   def entry=_keys[slot]
   if entry.len==2 && entry[0]==key {
      def ptr cached=_slot_buffer(slot)
      if cached { gfx.draw_effect_vertices(cached,int(entry[1]),true) }
      return true
   }
   _keys[slot]=[]
   false
}

fn end_cache(int slot,list key) {
   if _overflow || _used==0 { return }
   if slot==0 && !_blue { _blue=malloc(LIMIT*gfx.VERTEX_STRIDE) }
   if slot==1 && !_amber { _amber=malloc(LIMIT*gfx.VERTEX_STRIDE) }
   if slot==2 && !_third { _third=malloc(LIMIT*gfx.VERTEX_STRIDE) }
   def ptr dst=_slot_buffer(slot)
   if !dst { return }
   memcpy(dst,_buffer,_used*gfx.VERTEX_STRIDE)
   _keys[slot]=[key,_used]
}

fn _byte(f64 x) int { int(low(1.0,high(0.0,x))*255.0+0.5) }

fn pack(list tint) int {
   _byte(tint[0])|(_byte(tint[1])<<8)|(_byte(tint[2])<<16)|0xff000000
}

;; Call in triples. LIMIT is divisible by three so flush never splits a face.
fn vertex(f64 x,f64 y,f64 z,int color) {
   if !_buffer { _buffer=malloc(LIMIT*gfx.VERTEX_STRIDE) }
   if !_buffer { return }
   if _used==LIMIT { _overflow=true flush() }
   store_vertex64_typed(_buffer,_used,x,y,z,0.0,0.0,color)
   _used+=1
}

fn triangles(list vertices,list tint) {
   if !_buffer { _buffer=malloc(LIMIT*gfx.VERTEX_STRIDE) }
   if !_buffer || vertices.len%3!=0 { return }
   def int color=pack(tint)
   for p in vertices {
      if _used==LIMIT { _overflow=true flush() }
      store_vertex64_typed(_buffer,_used,p[0],p[1],p[2],0.0,0.0,color)
      _used+=1
   }
}

fn quad(list a,list b,list c,list d,list tint) { triangles([a,b,c,a,c,d],tint) }

;; Explicit physically lit solid surfaces. The effect shader recognizes only
;; material kinds 5 (paint), 6 (metal) and 7 (rubber) in the same 64-byte
;; stream. Plain box/quad/line keep their original UV=0, shaded vertex colours,
;; and unlit behaviour; no global material mode can leak into callers.
fn _material_vertex_xyz(f64 x,f64 y,f64 z,f64 nx,f64 ny,f64 nz,
   f64 u,f64 v,int color,int kind,f64 roughness) {
   if !_buffer { _buffer=malloc(LIMIT*gfx.VERTEX_STRIDE) }
   if !_buffer { return }
   if _used==LIMIT { _overflow=true flush() }
   store_vertex64_typed(_buffer,_used,x,y,z,float(kind)*8.0,roughness,color,0,nx,ny,nz)
   def ptr at=_buffer+_used*gfx.VERTEX_STRIDE
   store32_f32(at,u,OFF_U2)
   store32_f32(at,v,OFF_V2)
   _used+=1
}

fn vertex_material(f64 x,f64 y,f64 z,f64 nx,f64 ny,f64 nz,int color,int kind,f64 roughness) {
   "One physically lit vertex with its own normal (call in triples): smooth surfaces."
   _material_vertex_xyz(x,y,z,nx,ny,nz,0.0,0.0,color,kind,roughness)
}

fn grid_buffer(int count) ptr {
   "Borrow packed vertex scratch until emit_grid or the next grid. Render thread only."
   _grid_count=0
   if count<1 || count>LIMIT { return 0 }
   if count>_grid_capacity {
      def int size=count<1024 ? 1024 : count
      def ptr next=malloc(size*gfx.VERTEX_STRIDE)
      if !next { return 0 }
      if _grid { free(_grid) }
      _grid=next _grid_capacity=size
   }
   _grid_count=count
   _grid
}

fn emit_grid(int rows,int n,int skip,bool closed) {
   "Expand a packed grid into the solid stream. Open rows have an explicit seam vertex."
   if !_grid || rows<2 || n<2 || n>_grid_count || rows>_grid_count/n { return }
   _grid_count=0
   if !_buffer { _buffer=malloc(LIMIT*gfx.VERTEX_STRIDE) }
   if !_buffer { return }
   def int stride=gfx.VERTEX_STRIDE
   def int cells=closed ? n : n-1
   mut int row=0
   while row<rows-1 {
      if row!=skip {
         def ptr a=_grid+row*n*stride
         def ptr b=a+n*stride
         mut int k=0
         while k<cells {
            def int i=k*stride,j=(k+1==n ? 0 : k+1)*stride
            ;; A preceding primitive may leave just one triangle free.
            if _used>LIMIT-3 { _overflow=true flush() }
            def ptr first=_buffer+_used*stride
            __copy_mem(first,a+i,stride)
            __copy_mem(first+stride,b+i,stride)
            __copy_mem(first+2*stride,b+j,stride)
            _used+=3
            if _used>LIMIT-3 { _overflow=true flush() }
            def ptr last=_buffer+_used*stride
            __copy_mem(last,a+i,stride)
            __copy_mem(last+stride,b+j,stride)
            __copy_mem(last+2*stride,a+j,stride)
            _used+=3
            k+=1
         }
      }
      row+=1
   }
}

fn _pack_sample(ptr dst,int index,ptr src,int off,f64 mat,f64 roughness,int color) {
   store_vertex64_typed(dst,index,load64_f64(src,off),load64_f64(src,off+8),load64_f64(src,off+16),
      mat,roughness,color,0,load64_f64(src,off+24),load64_f64(src,off+32),load64_f64(src,off+40))
}

fn grid_material(ptr src,int rows,int n,int skip,int color,int kind,f64 roughness) {
   "Pack each f64 [x,y,z,nx,ny,nz] once, then emit closed rings except band skip."
   if !src || rows<2 || n<2 { return }
   def f64 mat=float(kind)*8.0
   ;; Keep scratch bounded even for grids wider than a batch. Pack
   ;; two adjacent row segments, repeating the shared column at a cut.
   if rows>LIMIT/n {
      for row in range(rows-1) {
         if row==skip { continue }
         mut int start=0
         while start<n {
            def int width=n-start<LIMIT/2 ? n-start+1 : LIMIT/2
            def ptr strip=grid_buffer(2*width)
            if !strip { return }
            for k in range(width) {
               def int col=start+k==n ? 0 : start+k
               def int off=(row*n+col)*48
               _pack_sample(strip,k,src,off,mat,roughness,color)
               _pack_sample(strip,width+k,src,off+n*48,mat,roughness,color)
            }
            emit_grid(2,width,-1,false)
            start+=width-1
         }
      }
      return
   }
   def ptr dst=grid_buffer(rows*n)
   if !dst { return }
   mut int i=0
   while i<rows*n {
      _pack_sample(dst,i,src,i*48,mat,roughness,color)
      i+=1
   }
   emit_grid(rows,n,skip,true)
}

fn _material_vertex(list p,list n,f64 u,f64 v,int color,int kind,f64 roughness) {
   _material_vertex_xyz(float(p[0]),float(p[1]),float(p[2]),
      float(n[0]),float(n[1]),float(n[2]),u,v,color,kind,roughness)
}

fn _mat_tri(list a,list b,list c,list normal,int color,int kind,f64 roughness,
   f64 au,f64 av,f64 bu,f64 bv,f64 cu,f64 cv) {
   _material_vertex(a,normal,au,av,color,kind,roughness)
   _material_vertex(b,normal,bu,bv,color,kind,roughness)
   _material_vertex(c,normal,cu,cv,color,kind,roughness)
}

fn quad_material(list a,list b,list c,list d,list tint,int kind,f64 roughness,
   list uv_a,list uv_b,list uv_c,list uv_d) {
   "A physically lit quadrilateral with outward face normal and metric local UV2."
   def f64 ax=float(b[0])-float(a[0]),ay=float(b[1])-float(a[1]),az=float(b[2])-float(a[2])
   def f64 bx=float(c[0])-float(a[0]),by=float(c[1])-float(a[1]),bz=float(c[2])-float(a[2])
   def f64 nx=ay*bz-az*by,ny=az*bx-ax*bz,nz=ax*by-ay*bx
   def f64 len=sqrt(nx*nx+ny*ny+nz*nz)
   if len<1e-10 { return }
   def list n=[nx/len,ny/len,nz/len]
   def int col=pack(tint)
   _mat_tri(a,b,c,n,col,kind,roughness,float(uv_a[0]),float(uv_a[1]),
      float(uv_b[0]),float(uv_b[1]),float(uv_c[0]),float(uv_c[1]))
   _mat_tri(a,c,d,n,col,kind,roughness,float(uv_a[0]),float(uv_a[1]),
      float(uv_c[0]),float(uv_c[1]),float(uv_d[0]),float(uv_d[1]))
}

fn _mat_corner_xyz(int i,int face,f64 px0,f64 py0,f64 pz0,
   f64 rx,f64 ry,f64 rz,f64 ux,f64 uy,f64 uz,f64 fx,f64 fy,f64 fz,
   f64 w,f64 h,f64 depth,int color,int kind,f64 roughness) {
   def f64 x=(i&1)!=0 ? w*0.5 : -w*0.5
   def f64 y=(i&2)!=0 ? h*0.5 : -h*0.5
   def f64 z=(i&4)!=0 ? depth*0.5 : -depth*0.5
   def f64 px=px0+rx*x+ux*y+fx*z
   def f64 py=py0+ry*x+uy*y+fy*z
   def f64 pz=pz0+rz*x+uz*y+fz*z
   def f64 sx=face==0 ? -fx : face==1 ? fx :
   face==2 ? -ux : face==3 ? -rx :
   face==4 ? rx : ux
   def f64 sy=face==0 ? -fy : face==1 ? fy :
   face==2 ? -uy : face==3 ? -ry :
   face==4 ? ry : uy
   def f64 sz=face==0 ? -fz : face==1 ? fz :
   face==2 ? -uz : face==3 ? -rz :
   face==4 ? rz : uz
   def f64 tu=face==3 || face==4 ? z+depth*0.5 : x+w*0.5
   def f64 tv=face==2 || face==5 ? z+depth*0.5 : y+h*0.5
   _material_vertex_xyz(px,py,pz,sx,sy,sz,tu,tv,color,kind,roughness)
}

fn _mat_corner(int i,int face,list p,list r,list u,list f,f64 w,f64 h,f64 depth,
   int color,int kind,f64 roughness) {
   _mat_corner_xyz(i,face,float(p[0]),float(p[1]),float(p[2]),
      float(r[0]),float(r[1]),float(r[2]),float(u[0]),float(u[1]),float(u[2]),
      float(f[0]),float(f[1]),float(f[2]),w,h,depth,color,kind,roughness)
}

fn box_material(list p,list right,list up,list ahead,f64 w,f64 h,f64 depth,
   list tint,int kind,f64 roughness) {
   "An oriented box with unbaked paint/metal/rubber tint and local-metre UVs."
   def int color=pack(tint)
   if !is_list(_box_order) || _box_order.len!=36 {
      _box_order=[0,1,3,0,3,2, 4,6,7,4,7,5, 0,4,5,0,5,1,
         0,2,6,0,6,4, 1,5,7,1,7,3, 2,3,7,2,7,6]
   }
   def f64 px0=float(p[0]),py0=float(p[1]),pz0=float(p[2])
   def f64 rx=float(right[0]),ry=float(right[1]),rz=float(right[2])
   def f64 ux=float(up[0]),uy=float(up[1]),uz=float(up[2])
   def f64 fx=float(ahead[0]),fy=float(ahead[1]),fz=float(ahead[2])
   for k in range(36) {
      _mat_corner_xyz(int(_box_order[k]),int(k/6),px0,py0,pz0,rx,ry,rz,ux,uy,uz,fx,fy,fz,w,h,depth,color,kind,roughness)
   }
}

;; Meshes in a frame of their own: set the frame with axes, then give
;; tri3/quad3 local coordinates. Plain floats all the way, so a few
;; thousand vertices take a fraction of a millisecond.
mut f64 _ox=0.0
mut f64 _oy=0.0
mut f64 _oz=0.0
mut f64 _rx=1.0
mut f64 _ry=0.0
mut f64 _rz=0.0
mut f64 _ux=0.0
mut f64 _uy=1.0
mut f64 _uz=0.0
mut f64 _fx=0.0
mut f64 _fy=0.0
mut f64 _fz=1.0

fn axes(list p,list r,list u,list f) {
   "The frame for tri3 and quad3: origin p, local x along r, y along u, z along f."
   _ox=float(p[0]) _oy=float(p[1]) _oz=float(p[2])
   _rx=float(r[0]) _ry=float(r[1]) _rz=float(r[2])
   _ux=float(u[0]) _uy=float(u[1]) _uz=float(u[2])
   _fx=float(f[0]) _fy=float(f[1]) _fz=float(f[2])
}

fn _local(f64 x,f64 y,f64 z,f64 nx,f64 ny,f64 nz,f64 su,f64 sv,int color,int kind,f64 roughness) {
   ;; Planar UVs from the axis the face looks along most, in metres, so
   ;; pieces cut from one surface keep one continuous grain.
   def f64 ax=abs(nx),ay=abs(ny),az=abs(nz)
   def f64 u=ax>ay && ax>az ? z : x,v=ay>=ax && ay>az ? z : y
   _material_vertex_xyz(_ox+_rx*x+_ux*y+_fx*z,_oy+_ry*x+_uy*y+_fy*z,_oz+_rz*x+_uz*y+_fz*z,
      _rx*nx+_ux*ny+_fx*nz,_ry*nx+_uy*ny+_fy*nz,_rz*nx+_uz*ny+_fz*nz,u*su,v*sv,color,kind,roughness)
}

fn tri3(f64 ax,f64 ay,f64 az,f64 bx,f64 by,f64 bz,f64 cx,f64 cy,f64 cz,
   f64 ox,f64 oy,f64 oz,int color,int kind,f64 roughness,f64 su=1.0,f64 sv=1.0) {
   "A lit triangle in the current frame, turned to face (ox, oy, oz)."
   def f64 ex=bx-ax,ey=by-ay,ez=bz-az,gx=cx-ax,gy=cy-ay,gz=cz-az
   mut f64 nx=ey*gz-ez*gy,ny=ez*gx-ex*gz,nz=ex*gy-ey*gx
   def f64 len=sqrt(nx*nx+ny*ny+nz*nz)
   if len<1e-12 { return }
   nx/=len ny/=len nz/=len
   if nx*ox+ny*oy+nz*oz>=0.0 {
      _local(ax,ay,az,nx,ny,nz,su,sv,color,kind,roughness)
      _local(bx,by,bz,nx,ny,nz,su,sv,color,kind,roughness)
      _local(cx,cy,cz,nx,ny,nz,su,sv,color,kind,roughness)
      return
   }
   _local(ax,ay,az,-nx,-ny,-nz,su,sv,color,kind,roughness)
   _local(cx,cy,cz,-nx,-ny,-nz,su,sv,color,kind,roughness)
   _local(bx,by,bz,-nx,-ny,-nz,su,sv,color,kind,roughness)
}

fn quad3(f64 ax,f64 ay,f64 az,f64 bx,f64 by,f64 bz,f64 cx,f64 cy,f64 cz,f64 dx,f64 dy,f64 dz,
   f64 ox,f64 oy,f64 oz,int color,int kind,f64 roughness,f64 su=1.0,f64 sv=1.0) {
   "Two triangles round the corners a, b, c, d."
   tri3(ax,ay,az,bx,by,bz,cx,cy,cz,ox,oy,oz,color,kind,roughness,su,sv)
   tri3(ax,ay,az,cx,cy,cz,dx,dy,dz,ox,oy,oz,color,kind,roughness,su,sv)
}

fn poly_material(list pts,list tint,int kind,f64 roughness) {
   "A flat convex polygon, counter-clockwise seen from its front."
   def a=pts[0],n=v.vcross(v.vsub(pts[1],a),v.vsub(pts[2],a))
   def int color=pack(tint)
   axes([0.0,0.0,0.0],[1.0,0.0,0.0],[0.0,1.0,0.0],[0.0,0.0,1.0])
   for i in range(1,pts.len-1) {
      def b=pts[i],c=pts[i+1]
      tri3(float(a[0]),float(a[1]),float(a[2]),float(b[0]),float(b[1]),float(b[2]),float(c[0]),float(c[1]),float(c[2]),
         float(n[0]),float(n[1]),float(n[2]),color,kind,roughness)
   }
}

fn bevel_material(list p,list r,list u,list f,f64 w,f64 h,f64 depth,f64 chamfer,
   list tint,int kind,f64 roughness) {
   "An oriented box with every edge and corner cut by `chamfer`."
   def int color=pack(tint)
   def f64 x=w*0.5,y=h*0.5,z=depth*0.5
   def f64 c=low(chamfer,0.9*low(x,low(y,z))),i=x-c,j=y-c,k=z-c
   axes(p,r,u,f)
   for a in range(2) {
      def f64 s=a==0 ? 1.0 : -1.0
      quad3(s*x,-j,-k,s*x,j,-k,s*x,j,k,s*x,-j,k,s,0.0,0.0,color,kind,roughness)
      quad3(-i,s*y,-k,i,s*y,-k,i,s*y,k,-i,s*y,k,0.0,s,0.0,color,kind,roughness)
      quad3(-i,-j,s*z,i,-j,s*z,i,j,s*z,-i,j,s*z,0.0,0.0,s,color,kind,roughness)
      for b in range(2) {
         def f64 t=b==0 ? 1.0 : -1.0
         quad3(s*x,t*j,-k,s*i,t*y,-k,s*i,t*y,k,s*x,t*j,k,s,t,0.0,color,kind,roughness)
         quad3(s*x,-j,t*k,s*i,-j,t*z,s*i,j,t*z,s*x,j,t*k,s,0.0,t,color,kind,roughness)
         quad3(-i,s*y,t*k,-i,s*j,t*z,i,s*j,t*z,i,s*y,t*k,0.0,s,t,color,kind,roughness)
         for d in range(2) {
            def f64 q=d==0 ? 1.0 : -1.0
            tri3(s*x,t*j,q*k,s*i,t*y,q*k,s*i,t*j,q*z,s,t,q,color,kind,roughness)
         }
      }
   }
}

fn plank_material(list p,list across,list along,list out,f64 w,f64 length,f64 thick,f64 chamfer,list tint,f64 roughness) {
   "A board lying on p, `thick` proud along `out`, with its two long edges cut. Paint noise is drawn out along the board as grain."
   def int color=pack(tint)
   def f64 x=w*0.5,y=length*0.5,i=x-chamfer
   axes(p,across,along,out)
   quad3(-i,-y,thick,i,-y,thick,i,y,thick,-i,y,thick,0.0,0.0,1.0,color,5,roughness,3.2,0.22)
   quad3(-x,-y,0.0,-i,-y,thick,-i,y,thick,-x,y,0.0,-1.0,0.0,1.0,color,5,roughness,3.2,0.22)
   quad3(x,-y,0.0,i,-y,thick,i,y,thick,x,y,0.0,1.0,0.0,1.0,color,5,roughness,3.2,0.22)
}

fn line_material(list a,list b,list tint,f64 width,int kind,f64 roughness) {
   "A square-profile material rod; UV metres follow the rod's length."
   def delta=v.vsub(b,a)
   def f64 length=sqrt(v.vdot(delta,delta))
   if length<1e-8 { return }
   def dir=v.vscale(delta,1.0/length)
   def ref=abs(float(dir[1]))>0.9 ? [1.0,0.0,0.0] : [0.0,1.0,0.0]
   def x=v.vscale(v.vunit(v.vcross(dir,ref)),0.5*width)
   def y=v.vcross(x,dir)
   def u=v.vadd(x,y),w=v.vsub(x,y)
   def a0=v.vadd(a,u),a1=v.vadd(a,w),a2=v.vsub(a,u),a3=v.vsub(a,w)
   def b0=v.vadd(b,u),b1=v.vadd(b,w),b2=v.vsub(b,u),b3=v.vsub(b,w)
   quad_material(a0,b0,b1,a1,tint,kind,roughness,[0.0,0.0],[length,0.0],[length,width],[0.0,width])
   quad_material(a1,b1,b2,a2,tint,kind,roughness,[0.0,0.0],[length,0.0],[length,width],[0.0,width])
   quad_material(a2,b2,b3,a3,tint,kind,roughness,[0.0,0.0],[length,0.0],[length,width],[0.0,width])
   quad_material(a3,b3,b0,a0,tint,kind,roughness,[0.0,0.0],[length,0.0],[length,width],[0.0,width])
   quad_material(a3,a2,a1,a0,tint,kind,roughness,[0.0,0.0],[width,0.0],[width,width],[0.0,width])
   quad_material(b0,b1,b2,b3,tint,kind,roughness,[0.0,0.0],[width,0.0],[width,width],[0.0,width])
}

fn proof_material_layout() bool {
   "Isolated regression proof: normals, UV2 metres and untagged legacy boxes."
   if _used!=0 { return false }
   def list p=[0.0,0.0,0.0],r=[1.0,0.0,0.0],u=[0.0,1.0,0.0],f=[0.0,0.0,1.0]
   box_material(p,r,u,f,2.0,1.0,0.6,[0.8,0.3,0.1,1.0],5,0.57)
   def bool painted=_used==36 && abs(float(load32_f32(_buffer,(3)*4))-40.0)<0.001 &&
   abs(float(load32_f32(_buffer,(4)*4))-0.57)<0.001 && abs(float(load32_f32(_buffer,(8)*4))+1.0)<0.001 &&
   abs(float(load32_f32(_buffer,(13)*4)))<0.001 && abs(float(load32_f32(_buffer,(14)*4)))<0.001 &&
   abs(float(load32_f32(_buffer,(6*16+8)*4))-1.0)<0.001 &&
   abs(float(load32_f32(_buffer,(30*16+7)*4))-1.0)<0.001 &&
   abs(float(load32_f32(_buffer,(31*16+13)*4))-2.0)<0.001
   _used=0
   box(p,r,u,f,2.0,1.0,0.6,[0.8,0.3,0.1,1.0])
   def bool legacy=_used==36 && abs(float(load32_f32(_buffer,(3)*4)))<0.001 &&
   abs(float(load32_f32(_buffer,(4)*4)))<0.001 && abs(float(load32_f32(_buffer,(13)*4)))<0.001 &&
   abs(float(load32_f32(_buffer,(14)*4)))<0.001
   _used=0
   ;; One skipped band, then two cells sharing the middle column.
   def ptr grid=grid_buffer(9)
   if !grid { return false }
   for i in range(9) { store_vertex64_typed(grid,i,float(i),0.0,0.0,40.0,0.5,0) }
   emit_grid(3,3,0,false)
   def expected=[3,6,7,3,7,4,4,7,8,4,8,5]
   mut bool ordered=_used==expected.len
   for i in range(expected.len) {
      if int(load32_f32(_buffer,i*gfx.VERTEX_STRIDE))!=int(expected[i]) { ordered=false }
   }
   _used=0
   painted && legacy && ordered
}

mut any _box_order=0

fn _shade(list tint,f64 k) int { _byte(float(tint[0])*k)|(_byte(float(tint[1])*k)<<8)|(_byte(float(tint[2])*k)<<16)|0xff000000 }

fn _corner(int i,f64 px,f64 py,f64 pz,f64 ax,f64 ay,f64 az,f64 bx,f64 by,f64 bz,f64 cx,f64 cy,f64 cz,int color) {
   ;; Bit 0 right (+a), bit 1 up (+b), bit 2 ahead (+c).
   def f64 sa=(i&1)!=0 ? 1.0 : -1.0,sb=(i&2)!=0 ? 1.0 : -1.0,sc=(i&4)!=0 ? 1.0 : -1.0
   vertex(px+sa*ax+sb*bx+sc*cx,py+sa*ay+sb*by+sc*cy,pz+sa*az+sb*bz+sc*cz,color)
}

;; An oriented box with the three-tone faces the range props use: bottom,
;; front and back dark, sides mid, top full. No lists are built.
fn box(list p,list right,list up,list ahead,f64 w,f64 h,f64 depth,list tint) {
   def f64 px=float(p[0]),py=float(p[1]),pz=float(p[2])
   def f64 ax=float(right[0])*w*0.5,ay=float(right[1])*w*0.5,az=float(right[2])*w*0.5
   def f64 bx=float(up[0])*h*0.5,by=float(up[1])*h*0.5,bz=float(up[2])*h*0.5
   def f64 cx=float(ahead[0])*depth*0.5,cy=float(ahead[1])*depth*0.5,cz=float(ahead[2])*depth*0.5
   def int dark=_shade(tint,0.57),mid=_shade(tint,0.78),full=_shade(tint,1.0)
   ;; Corner indices of the old point names: p0=0 p1=1 p2=3 p3=2 p4=4 p5=5 p6=7 p7=6.
   if !is_list(_box_order) || _box_order.len!=36 { _box_order=[0,1,3,0,3,2, 4,6,7,4,7,5, 0,4,5,0,5,1, 0,2,6,0,6,4, 1,5,7,1,7,3, 2,3,7,2,7,6] }
   def list order=_box_order
   ;; Plain branches, not a nested ternary: the ternary handed the colour on
   ;; shifted right one bit (tagged/raw mix), so bronze drew magenta and
   ;; brown drew teal.
   for k in range(36) {
      mut int c=full
      if k<18 { c=dark } elif k<30 { c=mid }
      _corner(int(order[k]),px,py,pz,ax,ay,az,bx,by,bz,cx,cy,cz,c)
   }
}

mut any _line_order=0

fn line(list a,list b,list tint,f64 width) {
   ;; Scalars only: ropes, cables and rods come through here every frame.
   def f64 ax=float(a[0]),ay=float(a[1]),az=float(a[2])
   def f64 bx=float(b[0]),by=float(b[1]),bz=float(b[2])
   def f64 dx=bx-ax,dy=by-ay,dz=bz-az
   def f64 l2=dx*dx+dy*dy+dz*dz
   if l2<0.0000000001 { return }
   def f64 l=sqrt(l2),fx=dx/l,fy=dy/l,fz=dz/l
   ;; Square axes: x = dir cross ref (up, or right for a steep line), y = x cross dir.
   mut f64 xx= -fz,xy=0.0,xz=fx
   if abs(fy)>0.9 { xx=0.0 xy=fz xz= -fy }
   def f64 k=0.5*width/sqrt(xx*xx+xy*xy+xz*xz)
   xx*=k xy*=k xz*=k
   def f64 yx=xy*fz-xz*fy,yy=xz*fx-xx*fz,yz=xx*fy-xy*fx
   def f64 ux=xx+yx,uy=xy+yy,uz=xz+yz,wx=xx-yx,wy=xy-yy,wz=xz-yz
   def int color=pack(tint)
   if !is_list(_line_order) || _line_order.len!=36 {
      ;; Corners 0-3 around a, 4-7 around b.
      _line_order=[0,1,2,0,2,3,4,5,6,4,6,7, 0,4,5,0,5,1,1,5,6,1,6,2,2,6,7,2,7,3,3,7,4,3,4,0]
   }
   if !_buffer { _buffer=malloc(LIMIT*gfx.VERTEX_STRIDE) }
   if !_buffer { return }
   for i in range(36) {
      def int c=int(_line_order[i]),side=c%4
      def f64 s=side<2 ? 1.0 : -1.0
      def f64 ox=side%2==0 ? ux*s : wx*s,oy=side%2==0 ? uy*s : wy*s,oz=side%2==0 ? uz*s : wz*s
      if _used==LIMIT { _overflow=true flush() }
      store_vertex64_typed(_buffer,_used,(c<4 ? ax : bx)+ox,(c<4 ? ay : by)+oy,(c<4 ? az : bz)+oz,0.0,0.0,color)
      _used+=1
   }
}
