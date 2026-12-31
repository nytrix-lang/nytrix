;; Lossless static meshlets. Each 48-byte GPU record contains uvec4
;; (vertex offset, primitive offset, vertex count, primitive count),
;; followed by vec4 min and max bounds. Global vertex IDs and packed
;; 8-bit local triangle indices are separate contiguous uint32 streams.
;; The primitive stream preserves the source index order so an indexed
;; renderer can draw the same geometry directly without expansion.
module core.os.render.viewer.graphics.geometry.meshlets(build,build_dag,release,meshlet_count,source_index_count,records,vertices,triangles,select_spans,span_first,span_count)
use core
use core.os.render.viewer.graphics.geometry.clusters as geo
use core.math.parse.3d.meshopt as dag

def int _header=64
def int _record=48

fn release(ptr p) { if p { free(p) } }

fn meshlet_count(ptr p) int { p ? load32(p,0) : 0 }

fn source_index_count(ptr p) int { p ? load32(p,24) : 0 }

fn records(ptr p) ptr { p ? ptr_add(p,_header) : 0 }

fn vertices(ptr p) ptr { p ? ptr_add(p,load32(p,4)) : 0 }

fn triangles(ptr p) ptr { p ? ptr_add(p,load32(p,8)) : 0 }

fn _idx(ptr p,int i,bool wide) int {
   wide ? int(load32(p,4*i)) : int(load16(p,2*i))
}

fn _finish(ptr rec,ptr src,int stride,ptr verts,int vo,int to,int vc,int tc) bool {
   store32(rec,vo,0) store32(rec,to,4)
   store32(rec,vc,8) store32(rec,tc,12)
   def first=int(load32(verts,vo*4))*stride
   mut f64 lx=load32_f32(src,first)
   mut f64 ly=load32_f32(src,first+4)
   mut f64 lz=load32_f32(src,first+8)
   mut f64 hx=lx
   mut f64 hy=ly
   mut f64 hz=lz
   mut i=0
   while i<vc {
      def off=int(load32(verts,(vo+i)*4))*stride
      def f64 x=load32_f32(src,off)
      def f64 y=load32_f32(src,off+4)
      def f64 z=load32_f32(src,off+8)
      ;; This range check rejects NaN and infinity as well as coordinates
      ;; too large to represent safely during camera transforms.
      if !(abs(x)<=1e30 && abs(y)<=1e30 && abs(z)<=1e30) { return false }
      if x<lx { lx=x } if y<ly { ly=y } if z<lz { lz=z }
      if x>hx { hx=x } if y>hy { hy=y } if z>hz { hz=z }
      i+=1
   }
   store32_f32(rec,lx,16) store32_f32(rec,ly,20) store32_f32(rec,lz,24)
   store32_f32(rec,hx,32) store32_f32(rec,hy,36) store32_f32(rec,hz,40)
   true
}

fn build(ptr src,int vcnt,int stride,ptr idx,int icnt,bool wide=false,int max_vertices=256,int max_triangles=128) ptr {
   "Partition an immutable indexed triangle stream into bounded meshlets. Positions are the first three f32s in each vertex. The returned slab owns its data and scratch."
   if !src || !idx || vcnt<1 || vcnt>16777216 || stride<12 || stride>4096 ||
   icnt<3 || icnt>16777216 || icnt%3!=0 || max_vertices<3 || max_vertices>256 ||
   max_triangles<1 || max_triangles>256 { return 0 }
   def int tc=icnt/3
   def int min_tris=min(max_triangles,int(max_vertices/3))
   def int cap=(tc+min_tris-1)/min_tris
   def int voff=_header+cap*_record
   def int toff=voff+icnt*4
   def int spanoff=toff+tc*4
   def int planeoff=(spanoff+cap*8+7)&~7
   def ptr p=zalloc(planeoff+192)
   if !p { return 0 }
   def ptr seen=zalloc(vcnt*4)
   if !seen { free(p) return 0 }
   defer { free(seen) }
   store32(p,voff,4) store32(p,toff,8) store32(p,spanoff,12) store32(p,planeoff,16)
   store32(p,icnt,24)
   def ptr vd=vertices(p)
   def ptr td=triangles(p)
   mut int n=0
   mut int vo=0
   mut int to=0
   mut int vc=0
   mut int nt=0
   while to+nt<tc {
      def int first=(to+nt)*3
      def int a=_idx(idx,first,wide)
      def int b=_idx(idx,first+1,wide)
      def int c=_idx(idx,first+2,wide)
      if a<0 || a>=vcnt || b<0 || b>=vcnt || c<0 || c>=vcnt { free(p) return 0 }
      mut int extra=0
      if load32(seen,a*4)==0 { extra+=1 }
      if b!=a && load32(seen,b*4)==0 { extra+=1 }
      if c!=a && c!=b && load32(seen,c*4)==0 { extra+=1 }
      if nt>=max_triangles || vc+extra>max_vertices {
         if n>=cap { free(p) return 0 }
         if !_finish(ptr_add(records(p),n*_record),src,stride,vd,vo,to,vc,nt) { free(p) return 0 }
         mut i=0
         while i<vc { store32(seen,0,int(load32(vd,(vo+i)*4))*4) i+=1 }
         n+=1 vo+=vc to+=nt vc=0 nt=0
         continue
      }
      mut int packed=0
      mut k=0
      while k<3 {
         def int v=k==0 ? a : (k==1 ? b : c)
         mut int local=int(load32(seen,v*4))
         if local==0 {
            store32(vd,v,(vo+vc)*4)
            vc+=1
            local=vc
            store32(seen,local,v*4)
         }
         packed=packed|((local-1)<<(k*8))
         k+=1
      }
      store32(td,packed,(to+nt)*4)
      nt+=1
   }
   if nt>0 {
      if n>=cap { free(p) return 0 }
      if !_finish(ptr_add(records(p),n*_record),src,stride,vd,vo,to,vc,nt) { free(p) return 0 }
      n+=1
   }
   store32(p,n,0)
   p
}

fn build_dag(ptr graph,ptr src,int vcnt,int stride) ptr {
   "Pack each explicit DAG cluster independently; never merge triangles across replacement-group boundaries. Record padding word 7 stores its group ID."
   if !graph || !src || vcnt<1 || vcnt>32768 || stride<12 || stride>4096 { return 0 }
   def int nodes=dag.node_count(graph)
   def int icnt=dag.index_count(graph)
   if nodes<1 || icnt<3 || icnt>196608 { return 0 }
   def int cap=dag.node_cluster_first(graph,nodes-1)+dag.node_cluster_count(graph,nodes-1)
   def int voff=_header+cap*_record
   def int toff=voff+icnt*4
   def int spanoff=toff+int(icnt/3)*4
   def int planeoff=(spanoff+cap*8+7)&~7
   def ptr p=zalloc(planeoff+192)
   if !p { return 0 }
   def ptr seen=zalloc(vcnt*4)
   if !seen { free(p) return 0 }
   defer { free(seen) }
   store32(p,voff,4) store32(p,toff,8) store32(p,spanoff,12) store32(p,planeoff,16)
   store32(p,icnt,24)
   def ptr vd=vertices(p)
   def ptr td=triangles(p)
   def ptr ix=dag.indices(graph)
   mut int vo=0
   mut int to=0
   mut int n=0
   mut int group=0
   while group<nodes {
      mut int c=0
      while c<dag.node_cluster_count(graph,group) {
         def int first=dag.cluster_first(graph,group,c)
         def int size=dag.cluster_indices(graph,group,c)
         if size<3 || size>192 || size%3!=0 || first<0 || first+size>icnt || n>=cap { free(p) return 0 }
         mut int vc=0
         mut int i=0
         while i<size {
            mut int packed=0
            mut int k=0
            while k<3 {
               def int v=load32(ix,4*(first+i+k))
               if v<0 || v>=vcnt { free(p) return 0 }
               mut int local=load32(seen,v*4)
               if local==0 {
                  store32(vd,v,(vo+vc)*4)
                  vc+=1 local=vc
                  store32(seen,local,v*4)
               }
               packed=packed|((local-1)<<(k*8))
               k+=1
            }
            store32(td,packed,(to+int(i/3))*4)
            i+=3
         }
         def ptr rec=ptr_add(records(p),n*_record)
         if !_finish(rec,src,stride,vd,vo,to,vc,int(size/3)) { free(p) return 0 }
         store32(rec,group,28)
         i=0
         while i<vc { store32(seen,0,int(load32(vd,(vo+i)*4))*4) i+=1 }
         vo+=vc to+=int(size/3) n+=1 c+=1
      }
      group+=1
   }
   if n!=cap || to*3!=icnt { free(p) return 0 }
   store32(p,n,0)
   p
}

fn _inside(ptr rec,ptr planes) bool {
   mut i=0
   while i<192 {
      def f64 nx=load64_f64(planes,i)
      def f64 ny=load64_f64(planes,i+8)
      def f64 nz=load64_f64(planes,i+16)
      def f64 d=load64_f64(planes,i+24)
      def f64 x=load32_f32(rec,nx>=0.0 ? 32 : 16)*nx
      def f64 y=load32_f32(rec,ny>=0.0 ? 36 : 20)*ny
      def f64 z=load32_f32(rec,nz>=0.0 ? 40 : 24)*nz
      if x+y+z+d < -0.00001*(abs(x)+abs(y)+abs(z)+abs(d)+1.0) { return false }
      i+=32
   }
   true
}

fn select_spans(ptr p,ptr frustum,list model) int {
   "Return coalesced visible ranges in the original indexed stream, without allocations. Negative means the caller must draw the whole mesh."
   if !p { return -1 }
   store32(p,0,20)
   def ptr planes=ptr_add(p,load32(p,16))
   if !geo.local_planes(frustum,model,planes) { return -1 }
   def ptr spans=ptr_add(p,load32(p,12))
   mut int written=0
   mut int i=0
   while i<meshlet_count(p) {
      def ptr rec=ptr_add(records(p),i*_record)
      if _inside(rec,planes) {
         def int first=3*int(load32(rec,4))
         def int n=3*int(load32(rec,12))
         if written>0 && int(load32(spans,8*(written-1)))+int(load32(spans,8*(written-1)+4))==first {
            store32(spans,int(load32(spans,8*(written-1)+4))+n,8*(written-1)+4)
         } else {
            store32(spans,first,8*written)
            store32(spans,n,8*written+4)
            written+=1
         }
      }
      i+=1
   }
   store32(p,written,20)
   written
}

fn span_first(ptr p,int i) int {
   if !p || i<0 || i>=load32(p,20) { return -1 }
   load32(p,load32(p,12)+8*i)
}

fn span_count(ptr p,int i) int {
   if !p || i<0 || i>=load32(p,20) { return 0 }
   load32(p,load32(p,12)+8*i+4)
}
