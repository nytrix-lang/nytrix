;; Empty-hand landscape edits. Refit only leaves touched by the footprint.
module core.os.render.viewer.engine.world.ground.sculpt(aim,apply,carry,outline,modes,history,save,load)
use core
use core.math (sqrt,sin,cos,floor)
use core.math.physics.bvh as tri
use core.math.physics.trace as cast
use core.os.render.viewer.graphics.geometry.relief as relief
use core.os.render.viewer.engine.world.ground.island as island
use core.os.render.viewer.engine.world.parts.solid as solid
use core.os (file_read)
use core.math.parse.data.json (json_encode,json_decode)
use core.os.render.viewer.base.shared.sessionfile as sessionfile

def list modes=["Sculpt","Flatten","Smooth","Terrace","Erode","Cliff","Road","River"]
mut ptr _ray=0

fn aim(ptr tree,list eye,list forward,f64 radius) dict {
   if !tree || !relief.available || eye.len!=3 || forward.len!=3 { return {} }
   if !_ray { _ray=cast.query() }
   def f64 x=float(eye[0]),y=float(eye[1]),z=float(eye[2])
   def f64 dx=10.0*float(forward[0]),dy=10.0*float(forward[1]),dz=10.0*float(forward[2])
   if !cast.ray(_ray,tree,x,y,z,dx,dy,dz) || cast.normal(_ray,1)<0.20 { return {} }
   def f64 f=cast.fraction(_ray),px=x+dx*f,py=y+dy*f,pz=z+dz*f
   if abs(island.ground(px,pz)-py)>0.5 { return {} }
   {"sculpt":true,"can_break":true,"can_place":true,"radius":radius,"point":[px,py,pz],"normal":[cast.normal(_ray,0),cast.normal(_ray,1),cast.normal(_ray,2)]}
}

fn _ground_face(ptr tree,int k) bool {
   ;; Both the static meadow and streamed ground use two-metre right
   ;; triangles. Ignore props, the gate, and other borrowed collision.
   def f64 x=tri.read_f(tree,k),z=tri.read_f(tree,k+2)
   if tri.read_f(tree,k+10)<=0.0 || x!=float(int(x)) || z!=float(int(z)) || (int(x)&1)!=0 { return false }
   mut int diagonal=0
   for j in [3,6] {
      def f64 a=abs(tri.read_f(tree,k+int(j))-x),b=abs(tri.read_f(tree,k+int(j)+2)-z)
      if (a!=0.0 && a!=2.0) || (b!=0.0 && b!=2.0) { return false }
      if a+b==4.0 { diagonal+=1 }
   }
   diagonal<=1
}

fn _ridges(ptr tree,int k) int {
   "Edge bits a sphere may rest on. The tree build clears level seams, and a mound turns those seams into ridges a foot would sink through."
   def f64 nx=tri.read_f(tree,k+9),ny=tri.read_f(tree,k+10),nz=tri.read_f(tree,k+11)
   mut int bits=0
   for e in range(3) {
      def int a=k+3*e,b=k+3*((e+1)%3),c=k+3*((e+2)%3)
      ;; The lattice neighbour across an edge has the mirrored corner.
      def f64 x=tri.read_f(tree,a)+tri.read_f(tree,b)-tri.read_f(tree,c),z=tri.read_f(tree,a+2)+tri.read_f(tree,b+2)-tri.read_f(tree,c+2)
      def f64 d=nx*(x-tri.read_f(tree,a))+ny*(island.ground(x,z)-tri.read_f(tree,a+1))+nz*(z-tri.read_f(tree,a+2))
      if d< -0.005 { bits=bits|(1<<e) }
   }
   bits
}

fn _refit(ptr tree,f64 x,f64 z,f64 radius) {
   mut list holders=[]
   mut int node=tri.BVH_ROOT
   def int end=node+tri.nodes(tree)*tri.stride
   while node<end {
      if tri.read_f(tree,node)>x+radius || tri.read_f(tree,node+3)<x-radius ||
      tri.read_f(tree,node+2)>z+radius || tri.read_f(tree,node+5)<z-radius {
         node=int(tri.read_f(tree,node+8)) continue
      }
      holders=holders.append(node)
      def int first=int(tri.read_f(tree,node+6)),n=int(tri.read_f(tree,node+7))
      node+=tri.stride
      for i in range(n) {
         def int k=tri.face(tree,first+i)
         if !_ground_face(tree,k) { continue }
         for j in [0,3,6] {
            def int v=k+int(j)
            def f64 a=tri.read_f(tree,v),b=tri.read_f(tree,v+2)
            if abs(a-x)<=radius && abs(b-z)<=radius { tri.write_f(tree,v+1,island.ground(a,b)) }
         }
         def f64 ax=tri.read_f(tree,k+3)-tri.read_f(tree,k),ay=tri.read_f(tree,k+4)-tri.read_f(tree,k+1),az=tri.read_f(tree,k+5)-tri.read_f(tree,k+2)
         def f64 bx=tri.read_f(tree,k+6)-tri.read_f(tree,k),by=tri.read_f(tree,k+7)-tri.read_f(tree,k+1),bz=tri.read_f(tree,k+8)-tri.read_f(tree,k+2)
         def f64 nx=ay*bz-az*by,ny=az*bx-ax*bz,nz=ax*by-ay*bx
         def f64 inv=1.0/sqrt(nx*nx+ny*ny+nz*nz)
         tri.write_f(tree,k+9,nx*inv) tri.write_f(tree,k+10,ny*inv) tri.write_f(tree,k+11,nz*inv)
         tri.write_f(tree,k+13,float(_ridges(tree,k)))
      }
   }
   if holders.len>0 { tri.move(tree,[],holders,0.0,0.0,0.0) }
}

fn _shape(str mode,f64 x,f64 z,f64 radius,f64 amount,int mirror,int layer) list {
   def f64 strength=abs(amount)
   if !(radius>=2.0 && radius<=12.0 && abs(x)<500000.0 && abs(z)<500000.0 && strength<=1.0) { return [] }
   def int a=int(floor(x*0.5)),b=int(floor((z+1.0)*0.5)),r=int(radius*0.5)+1
   def f64 centre=island.ground(x,z)
   mut list edits=[]
   for j in range(b-r,b+r+1) { for i in range(a-r,a+r+1) {
         def f64 u=float(2*i),v=float(2*j-1),dx=u-x,dz=v-z
         def f64 w=1.0-(dx*dx+dz*dz)/(radius*radius)
         if w<=0.0 { continue }
         ;; Where the two brush circles overlap, take the nearer centre once.
         if mirror==1 && (u*x<0.0 || (x==0.0 && u<0.0)) { continue }
         if mirror==2 && (v*z<0.0 || (z==0.0 && v<0.0)) { continue }
         def f64 h=island.ground(u,v)
         mut f64 delta=centre-h
         if amount==0.0 { delta= -relief.layer_at(i,j,layer) }
         elif mode=="Sculpt" { delta=amount*w }
         elif mode=="Cliff" {
            ;; Flat plateau with a narrow, eased lip.
            def f64 t=min(1.0,w*3.0)
            delta=amount*t*t*(3.0-2.0*t)
         } elif mode=="Road" {
            ;; Plane through the centre with a smooth shoulder on either side.
            def f64 t=min(1.0,w*1.6)
            delta=(centre-h)*strength*t*t*(3.0-2.0*t)
         } elif mode=="River" {
            ;; Scoop a rounded channel. Reverse the stroke to fill its bed.
            delta=amount*w*w*(3.0-2.0*w)
         } elif mode=="Terrace" { delta=floor(h+0.5)-h }
         elif mode=="Smooth" || mode=="Erode" {
            delta=0.0
            for dir in [[2,0],[-2,0],[0,2],[0,-2]] {
               def f64 du=float(dir[0]),dv=float(dir[1])
               def f64 diff=island.ground(u+du,v+dv)-h
               if mode=="Smooth" { delta+=0.25*diff }
               else {
                  ;; Exchange loose material only across steep edges. Equal
                  ;; weights at both ends keep the transfer symmetric.
                  def f64 other=1.0-((dx+du)*(dx+du)+(dz+dv)*(dz+dv))/(radius*radius)
                  if other>0.0 && abs(diff)>0.8 { delta+=0.125*other*(diff>0.0 ? diff-0.8 : diff+0.8) }
               }
            }
         } elif mode!="Flatten" { return [] }
         if amount!=0.0 {
            if mode=="Sculpt" { delta*=w }
            elif mode=="Terrace" || mode=="Smooth" || mode=="Erode" || mode=="Flatten" { delta*=w*strength }
         }
         if abs(delta)>0.00001 { edits=edits.append([i,j,delta]) }
         elif amount!=0.0 { continue }
         if mirror==1 && i!=0 { edits=edits.append([-i,j,amount==0.0 ? -relief.layer_at(-i,j,layer) : delta]) }
         if mirror==2 { edits=edits.append([i,1-j,amount==0.0 ? -relief.layer_at(i,1-j,layer) : delta]) }
      } }
   edits
}

fn _refresh(ptr root,list area) {
   def f64 x=float(area[0]),z=float(area[1]),r=float(area[2])+2.0
   _refit(root,x,z,r)
   if int(area[3])==1 { _refit(root,-x,z,r) }
   if int(area[3])==2 { _refit(root,x,-z,r) }
}

fn _values(list edits,int layer) list {
   mut list values=[]
   for e in edits { values=values.append([e[0],e[1],relief.layer_at(int(e[0]),int(e[1]),layer)]) }
   values
}

fn history(ptr root,dict journal,bool redo,int layer=0) bool {
   "Undo or redo a local stroke, including its mirror, as one operation."
   def key=redo ? "redo" : "undo"
   def back=redo ? "undo" : "redo"
   def page=journal.get(layer,{})
   def stack=page.get(key,[])
   if !root || stack.len==0 || int(journal.get("revision",-1))!=relief.revision { return false }
   def entry=stack[stack.len-1]
   mut list edits=[]
   for e in entry[redo ? 2 : 1] {
      def f64 h=relief.layer_at(int(e[0]),int(e[1]),layer)
      edits=edits.append([e[0],e[1],float(e[2])-h])
   }
   if !relief.adjust(edits,layer) { return false }
   page[key]=stack[0:stack.len-1]
   page[back]=page.get(back,[]).append(entry)
   journal["revision"]=relief.revision
   if layer!=2 { _refresh(root,entry[0]) }
   true
}

fn save(str file) bool {
   if file=="" || !relief.available { return false }
   sessionfile.write_text(file,json_encode(["ny-meadow-2",relief.rows()]))
}

fn load(ptr root,str file) bool {
   if !root || !relief.available || file=="" { return false }
   match file_read(file) {
      ok(data) -> {
         if data.len>2097152 { return false }
         def doc=json_decode(data)
         if !is_list(doc) || doc.len!=2 || (doc[0]!="ny-meadow-1" && doc[0]!="ny-meadow-2") || !is_list(doc[1]) { return false }
         def old=relief.rows()
         if !relief.replace_rows(doc[1]) { return false }
         ;; Refit both removed and introduced tiles, plus one cell on
         ;; each border for normals and contact edges.
         mut dict seen={}
         for rows in [old,doc[1]] {
            for row in rows {
               def int x=int(row[0])>>4,z=int(row[1])>>4,key=x*65536+z
               if seen.contains(key) { continue }
               seen[key]=true
               _refit(root,float(x*32+15),float(z*32+14),17.0)
            }
         }
         return true
      }
      err(_) -> { return false }
   }
}

fn apply(ptr root,dict target,f64 amount,dict journal={}) bool {
   if !root || !target.get("sculpt",false) || !relief.available { return false }
   def list at=target.get("point",[])
   if at.len!=3 || !target.contains("radius") { return false }
   def f64 x=float(at[0]),z=float(at[2]),radius=float(target["radius"])
   def int layer=int(target.get("layer",0))
   if layer<0 || layer>2 { return false }
   def str mode=layer==2 ? "Sculpt" : to_str(target.get("mode","Sculpt"))
   def int mirror=int(target.get("mirror",0))
   if mirror<0 || mirror>2 { return false }
   if layer==0 && mirror==0 && !journal.get("record",false) && (amount==0.0 || mode=="Sculpt") {
      ;; Preserve the shared stroke protocol and its allocation-free path.
      if !relief.stamp(x,z,radius,amount) { return false }
      _refit(root,x,z,radius+2.0)
      return true
   }
   def list edits=_shape(mode,x,z,radius,amount,mirror,layer)
   def list area=[x,z,radius,mirror]
   def bool record=journal.get("record",false)
   def list before=record ? _values(edits,layer) : []
   def int revision=relief.revision
   if !relief.adjust(edits,layer) { return false }
   if record {
      if int(journal.get("revision",-1))!=revision {
         for i in range(3) { journal[i]={} }
      }
      def page=journal.get(layer,{})
      mut list undo=page.get("undo",[])
      if undo.len>=32 { undo=undo[1:undo.len] }
      page["undo"]=undo.append([area,before,_values(edits,layer)])
      page["redo"]=[] journal[layer]=page journal["revision"]=relief.revision
   }
   if layer!=2 { _refresh(root,area) }
   true
}

fn carry(ptr root,dict b) bool {
   "Stand a body on ground that rose into it. Collision is one-sided, so a buried foot sphere would fall through."
   def f64 x=float(b["x"]),z=float(b["z"]),top=island.ground(x,z)+1.5
   if float(b["y"])>=top { return false }
   if !_ray { _ray=cast.query() }
   ;; b.y is the centre of the 0.18 m foot sphere. Lower that sphere onto
   ;; the new facets: beside a steep mound it rests on a neighbouring slope.
   if !cast.sphere(_ray,root,x,top,z,0.0,-2.5,0.0,0.18) { return false }
   def f64 y=top-2.5*cast.fraction(_ray)
   if float(b["y"])>=y-0.0005 { return false }
   b["y"]=y+0.002
   if float(b["vy"])<0.0 { b["vy"]=0.0 }
   true
}

fn outline(dict target) {
   if !target.get("sculpt",false) { return }
   def list p=target["point"]
   def f64 radius=float(target["radius"])
   _ring(p,radius)
   def int mirror=int(target.get("mirror",0))
   if mirror==1 && p[0]!=0.0 { _ring([-float(p[0]),p[1],p[2]],radius) }
   if mirror==2 && p[2]!=0.0 { _ring([p[0],p[1],-float(p[2])],radius) }
}

fn _ring(list p,f64 radius) {
   mut list prev=[]
   for i in range(41) {
      def f64 a=float(i)*0.15707963267949,x=float(p[0])+radius*cos(a),z=float(p[2])+radius*sin(a)
      def list point=[x,island.ground(x,z)+0.085,z]
      if i>0 { solid.line(prev,point,[0.44,0.98,0.82,0.85],0.022) }
      prev=point
   }
}
