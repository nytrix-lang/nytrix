;; Keywords: gltf mesh triangles skin positions soup bake
;; Flat typed triangle soup from a loaded glTF, for tools and solvers that need
;; the shape itself instead of draw calls. Positions are f64 triples.
module core.math.parse.3d.gltf.geometry(soup,release,skin,part,collide,bounds,skin_joints)
use core
use core.tbuf (f64buf_new,f64buf_load,f64buf_store,i32buf_new,i32buf_load,i32buf_store)
use core.math.parse.3d.gltf as gltf
use core.math.parse.3d.gltf.load as load
use core.math.parse.3d.gltf.animation as anim
use core.math.physics.bvh as tri

fn _component(ptr p,int off,int kind) f64 {
   if kind==5126 { return float(load32_f32(p,off)) }
   if kind==5121 { return float(load8(p,off)) }
   if kind==5123 { return float(load8(p,off)+(load8(p,off+1)<<8)) }
   if kind==5125 { return float(load8(p,off)+(load8(p,off+1)<<8)+(load8(p,off+2)<<16)+(load8(p,off+3)<<24)) }
   0.0
}

fn _read(dict data,int index,int width,ptr out,int first) int {
   def any rec=load._gltf_resolve_accessor_data(data["gltf"],index,data.get("binary_data",0))
   if !is_dict(rec) { return 0 }
   def ptr p=rec["ptr"]
   def int n=int(rec["count"]),kind=int(rec["comp"]),step=int(rec["stride"])
   def int size=kind==5121 ? 1 : (kind==5123 ? 2 : 4)
   def f64 scale=rec["normalized"] ? (kind==5121 ? 1.0/255.0 : (kind==5123 ? 1.0/65535.0 : 1.0)) : 1.0
   for i in range(n) {
      for k in range(width) { f64buf_store(out,(first+i)*width+k,_component(p,i*step+k*size,kind)*scale) }
   }
   load._gltf_release_accessor_data(rec)
   n
}

;; Meshes placed by unskinned nodes are baked into world space. A skinned mesh
;; stays in bind space until `skin` is called.
fn soup(dict data) dict {
   def doc=data["gltf"],accessors=doc.get("accessors",[]),meshes=doc.get("meshes",[]),nodes=doc.get("nodes",[])
   mut list uses=[]
   mut int points=0,corners=0,skin_index= -1
   def world=gltf.gltf_rebuild_animated_mats(data,{})
   for i in range(nodes.len) {
      def node=nodes[i]
      if !node.contains("mesh") { continue }
      def bool bound=node.contains("skin")
      if bound && skin_index<0 { skin_index=int(node["skin"]) }
      for prim in meshes[int(node["mesh"])]["primitives"] {
         if int(prim.get("mode",4))!=4 || !prim.get("attributes",{}).contains("POSITION") { continue }
         def int n=int(accessors[int(prim["attributes"]["POSITION"])]["count"])
         uses=uses.append([prim,n,bound ? -1 : i])
         points+=n
         corners+=prim.contains("indices") ? int(accessors[int(prim["indices"])]["count"]) : n
      }
   }
   def ptr p=f64buf_new(points*3+3),joints=f64buf_new(points*4+4),weights=f64buf_new(points*4+4),scratch=f64buf_new(corners+3)
   def ptr index=i32buf_new(corners+3),paint=i32buf_new(corners/3+1)
   mut int at=0,corner=0
   for use_ in uses {
      def prim=use_[0]
      def int n=int(use_[1]),node=int(use_[2])
      def attrs=prim["attributes"]
      _=_read(data,int(attrs["POSITION"]),3,p,at)
      if node>=0 {
         def m=world.get(node)
         for i in range(at,at+n) {
            def f64 x=f64buf_load(p,i*3),y=f64buf_load(p,i*3+1),z=f64buf_load(p,i*3+2)
            for k in range(3) { f64buf_store(p,i*3+k,float(m[k])*x+float(m[k+4])*y+float(m[k+8])*z+float(m[k+12])) }
         }
      }
      if attrs.contains("JOINTS_0") && attrs.contains("WEIGHTS_0") {
         _=_read(data,int(attrs["JOINTS_0"]),4,joints,at)
         _=_read(data,int(attrs["WEIGHTS_0"]),4,weights,at)
      }
      mut int count=n
      if prim.contains("indices") { count=_read(data,int(prim["indices"]),1,scratch,0) }
      else { for i in range(n) { f64buf_store(scratch,i,float(i)) } }
      for i in range(count) { i32buf_store(index,corner+i,at+int(f64buf_load(scratch,i))) }
      for i in range(count/3) { i32buf_store(paint,corner/3+i,int(prim.get("material",0))) }
      at+=n corner+=count
   }
   free(scratch)
   {"points":p,"count":at,"index":index,"faces":corner/3,"paint":paint,"joints":joints,"weights":weights,"skin":skin_index}
}

fn release(dict s) {
   for key in ["points","index","paint","joints","weights"] { if s.contains(key) { def ptr p=s[key] free(p) } }
}

fn skin_joints(dict data,int index=0) list { data["gltf"].get("skins",[]).get(index,{}).get("joints",[]) }

;; Pose the bind-space points of `s` with animated node matrices.
fn skin(dict data,dict s,dict mats) ptr {
   def int n=int(s["count"])
   def ptr out=f64buf_new(n*3+3)
   def ptr src=s["points"]
   def ptr joints=s["joints"]
   def ptr weights=s["weights"]
   def rows=anim.gltf_skin_joint_mats(data,int(s["skin"]),mats,0)
   def int bones=rows.len
   def ptr m=f64buf_new(bones*16+16)
   for j in range(bones) { def row=rows[j] for k in range(16) { f64buf_store(m,j*16+k,float(row[k])) } }
   for i in range(n) {
      def f64 x=f64buf_load(src,i*3),y=f64buf_load(src,i*3+1),z=f64buf_load(src,i*3+2)
      mut f64 a=0.0,b=0.0,c=0.0
      for k in range(4) {
         def f64 w=f64buf_load(weights,i*4+k)
         if w>0.0 {
            def int o=int(f64buf_load(joints,i*4+k))*16
            a+=w*(f64buf_load(m,o)*x+f64buf_load(m,o+4)*y+f64buf_load(m,o+8)*z+f64buf_load(m,o+12))
            b+=w*(f64buf_load(m,o+1)*x+f64buf_load(m,o+5)*y+f64buf_load(m,o+9)*z+f64buf_load(m,o+13))
            c+=w*(f64buf_load(m,o+2)*x+f64buf_load(m,o+6)*y+f64buf_load(m,o+10)*z+f64buf_load(m,o+14))
         }
      }
      f64buf_store(out,i*3,a) f64buf_store(out,i*3+1,b) f64buf_store(out,i*3+2,c)
   }
   free(m)
   out
}

fn bounds(dict s) list {
   mut list box=[1.0e30,1.0e30,1.0e30,-1.0e30,-1.0e30,-1.0e30]
   def ptr p=s["points"]
   for i in range(int(s["count"])) {
      for k in range(3) {
         def f64 v=f64buf_load(p,i*3+k)
         if v<float(box[k]) { box[k]=v }
         if v>float(box[k+3]) { box[k+3]=v }
      }
   }
   box
}

;; Build a collision tree from the soup.
fn collide(dict s) ptr {
   def int faces=int(s["faces"])
   def ptr t=tri.create(faces+1)
   def ptr p=s["points"]
   def ptr ix=s["index"]
   for f in range(faces) {
      def int a=i32buf_load(ix,f*3)*3,b=i32buf_load(ix,f*3+1)*3,c=i32buf_load(ix,f*3+2)*3
      _=tri.add(t,f64buf_load(p,a),f64buf_load(p,a+1),f64buf_load(p,a+2),f64buf_load(p,b),f64buf_load(p,b+1),f64buf_load(p,b+2),
         f64buf_load(p,c),f64buf_load(p,c+1),f64buf_load(p,c+2),f)
   }
   _=tri.build(t)
   t
}

;; Faces that follow the given node ids, as a new index buffer.
fn part(dict data,dict s,list ids) list {
   def order=skin_joints(data,int(s["skin"]))
   def int faces=int(s["faces"])
   def ptr out=i32buf_new(faces*3+3)
   def ptr ix=s["index"]
   def ptr joints=s["joints"]
   def ptr weights=s["weights"]
   def ptr keep=f64buf_new(order.len+1)
   for j in range(order.len) { f64buf_store(keep,j,ids.contains(int(order[j])) ? 1.0 : 0.0) }
   mut int n=0
   for f in range(faces) {
      def int v=i32buf_load(ix,f*3)
      mut int best=0
      for k in range(1,4) { if f64buf_load(weights,v*4+k)>f64buf_load(weights,v*4+best) { best=k } }
      if f64buf_load(keep,int(f64buf_load(joints,v*4+best)))>0.0 {
         for k in range(3) { i32buf_store(out,n*3+k,i32buf_load(ix,f*3+k)) }
         n+=1
      }
   }
   free(keep)
   [out,n]
}
